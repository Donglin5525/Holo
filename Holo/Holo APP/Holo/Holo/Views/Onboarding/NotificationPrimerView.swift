//
//  NotificationPrimerView.swift
//  Holo
//
//  通知权限「说明页」：建完第一个打卡习惯后、系统询问之前的一屏。
//  只回答三件事——会发什么、什么时候发、能不能关；不堆功能介绍。
//  排印遵循设计规范「反 AI 味减法红线」：无卡、无装饰图标、衬线标题、一页一橙。
//  由 App 根视图用置顶弹层呈现（见 HoloApp 的 notificationPermission.primerRequest）。
//

import SwiftUI

struct NotificationPrimerView: View {

    let request: NotificationPrimerRequest
    let onAccept: () -> Void
    let onDecline: () -> Void
    var onChangeTime: ((Int, Int) -> Void)? = nil

    private var bodyText: String {
        switch request.kind {
        case .habit:
            return String(localized: "今天打完卡就不会再打扰你，每周也会送你一份本周回顾。时间随时可以改，也可以在设置里关掉。")
        case .firstBooking:
            return String(localized: "每周会送你一份本周回顾，帮你看看这周的花销和记录；平时不会打扰你，随时可以在设置里关掉。")
        }
    }

    var body: some View {
        // 置顶弹层在 iPhone 上是整页卡片：文案留在上三分之一，按钮沉底，中间自然留白
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: HoloSpacing.xxl)

            if request.kind == .habit, let onChangeTime {
                OnboardingReminderTimeHeadline(
                    hour: request.hour,
                    minute: request.minute,
                    titleSize: 30,
                    timeSize: 30,
                    accessibilityId: "notification.primer.reminderTimeButton",
                    onChangeTime: onChangeTime
                )
            } else if request.kind == .habit {
                Text("\(request.timeText)\n" + String(localized: "提醒你打卡？"))
                    .font(.holoEditorialSerifFixed(size: 30, bold: true))
                    .foregroundColor(.holoToolText)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("每周帮你理一遍，\n要提醒你吗？")
                    .font(.holoEditorialSerifFixed(size: 30, bold: true))
                    .foregroundColor(.holoToolText)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HoloHairlineDivider()
                .padding(.vertical, HoloSpacing.lg)

            Text(bodyText)
                .font(.holoBody)
                .foregroundColor(.holoToolTextSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()

            VStack(spacing: HoloSpacing.xs) {
                Button(String(localized: "好，提醒我"), action: onAccept)
                    .buttonStyle(.holoPrimaryFullWidth)
                Button(String(localized: "先不用"), action: onDecline)
                    .buttonStyle(.holoGhostInk)
            }
        }
        .padding(.horizontal, HoloSpacing.xl)
        .padding(.bottom, HoloSpacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color.holoToolBackground.ignoresSafeArea())
    }
}

/// 可原地点击修改时刻的打卡提醒标题与滚轮弹层（新手引导记好页与独立通知说明页共用）。
struct OnboardingReminderTimeHeadline: View {

    let hour: Int
    let minute: Int
    var titleSize: CGFloat = 22
    var timeSize: CGFloat = 24
    let accessibilityId: String
    let onChangeTime: (Int, Int) -> Void

    @State private var showTimePicker = false
    @State private var draftTime = Date()

    private var timeText: String {
        NotificationPrimerPolicy.timeText(hour: hour, minute: minute)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                draftTime = Calendar.current.date(
                    bySettingHour: hour,
                    minute: minute,
                    second: 0,
                    of: Date()
                ) ?? Date()
                showTimePicker = true
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(timeText)
                        .font(.holoEditorialSerifFixed(size: timeSize, bold: true))
                        .foregroundColor(.holoToolText)
                        .underline(color: .holoToolAction)

                    HStack(spacing: 3) {
                        Text("修改时间")
                            .font(.system(size: 13, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundColor(.holoToolAction)
                }
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            .accessibilityIdentifier(accessibilityId)
            .accessibilityLabel(Text(String(localized: "\(timeText)，修改时间")))

            Text("提醒你打卡？")
                .font(.holoEditorialSerifFixed(size: titleSize, bold: true))
                .foregroundColor(.holoToolText)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $showTimePicker) {
            pickerSheet
        }
    }

    private var pickerSheet: some View {
        VStack(spacing: 12) {
            Text("选择打卡提醒时间")
                .font(.holoEditorialSerifFixed(size: 18, bold: true))
                .foregroundColor(.holoToolText)
                .padding(.top, 8)

            DatePicker(
                "",
                selection: $draftTime,
                displayedComponents: .hourAndMinute
            )
            #if canImport(UIKit)
            .datePickerStyle(.wheel)
            #endif
            .labelsHidden()
            .environment(\.locale, SeedLanguage.current.displayLocale)
            .onChange(of: draftTime) { _, newValue in
                commitDraft(newValue)
            }

            Button("完成") {
                commitDraft(draftTime)
                showTimePicker = false
            }
            .buttonStyle(.holoPaperInk)
            .accessibilityIdentifier("onboarding.reminderTimePicker.done")
            .padding(.bottom, 8)
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.top, 12)
        // 标题 + 216pt 滚轮 + 完成按钮自然高度略超 320pt，按内容贴合避免压到按钮
        .holoContentFittedSheet(navigationBar: false)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(HoloPaperMetrics.sheetCornerRadius)
        .presentationBackground(Color.holoToolBackground)
    }

    private func commitDraft(_ date: Date) {
        let calendar = Calendar.current
        let pickedHour = calendar.component(.hour, from: date)
        let pickedMinute = calendar.component(.minute, from: date)
        onChangeTime(pickedHour, pickedMinute)
    }
}
