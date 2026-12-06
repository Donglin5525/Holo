//
//  OnboardingDoneView.swift
//  Holo
//
//  新手引导 V6「记好页」：
//  复用真实新建页保存后的一句回应 + 通知说明页文案（仅当系统通知未询问且未问过时展示提醒块）。
//

import SwiftUI

struct OnboardingDoneView: View {

    let completion: OnboardingDoorCompletion
    let showsReminderPrimer: Bool
    let onRecordAnother: () -> Void
    let onSkipReminderAndEnter: () -> Void
    let onAcceptReminder: () -> Void
    var onChangeReminderTime: (Int, Int) -> Void = { _, _ in }

    private var doneTitle: String {
        switch completion.door {
        case .habit:
            return String(localized: "开始了。")
        case .goal:
            return String(localized: "立好了。")
        case .thought, .task, .money, .none:
            return String(localized: "记下了。")
        }
    }

    private var doneSubtitle: String {
        switch completion.door {
        case .thought:
            return String(localized: "这句话会留着。日子久了翻回来，常会愣一下。")
        case .task:
            return String(localized: "放进待办清单了，重要的小事不怕忘。")
        case .money:
            return String(localized: "记上几笔之后，钱花去哪儿了就会一目了然。")
        case .habit:
            return String(localized: "每天点一下就算数，漏了也没关系。")
        case .goal:
            return String(localized: "方向定下来，剩下的日子一步步靠近就好。")
        case .none:
            return ""
        }
    }

    private var usesHabitReminderCopy: Bool {
        completion.door == .habit && (completion.habitReminder?.usesCheckInReminderCopy ?? false)
    }

    private var nonHabitReminderTitle: String {
        switch completion.door {
        case .task:
            return String(localized: "待办到点时，\n要提醒你吗？")
        case .money:
            return String(localized: "每周帮你理一遍，\n要提醒你吗？")
        case .goal:
            return String(localized: "每周回头看看进度，\n要提醒你吗？")
        case .thought, .habit, .none:
            return String(localized: "每周回看一次，\n要提醒你吗？")
        }
    }

    private var reminderBody: String {
        if usesHabitReminderCopy {
            return String(localized: "今天打完卡就不会再打扰你，每周也会送你一份本周回顾。时间随时可以改，也可以在设置里关掉。")
        }
        switch completion.door {
        case .task:
            return String(localized: "允许通知后，设了时间的待办会准时提醒你；平时不会乱发消息，随时可以在设置里关掉。")
        case .money:
            return String(localized: "每周会送你一份本周回顾，帮你看看这周的花销和记录；平时不会打扰你，随时可以在设置里关掉。")
        case .goal:
            return String(localized: "每周会提醒你看看目标进度和这周的记录，平时不会打扰你，随时可以在设置里关掉。")
        case .thought, .habit, .none:
            return String(localized: "每周会提醒你回头翻翻这周记下的内容，平时不会打扰你，随时可以在设置里关掉。")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer().frame(height: 56)

                    Text(doneTitle)
                        .font(.holoEditorialSerifFixed(size: 30, bold: true))
                        .foregroundColor(.holoToolText)
                        .lineSpacing(4)
                        .accessibilityIdentifier("onboarding.done.title")

                    Text(doneSubtitle)
                        .font(.system(size: 15))
                        .foregroundColor(.holoToolTextSecondary)
                        .lineSpacing(6)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)

                    if showsReminderPrimer {
                        HoloHairlineDivider()
                            .padding(.vertical, 18)

                        if usesHabitReminderCopy, let habitReminder = completion.habitReminder {
                            let effective = habitReminder.effectiveTime
                            OnboardingReminderTimeHeadline(
                                hour: effective.hour,
                                minute: effective.minute,
                                titleSize: 22,
                                timeSize: 24,
                                accessibilityId: "onboarding.done.reminderTimeButton",
                                onChangeTime: onChangeReminderTime
                            )
                        } else {
                            Text(nonHabitReminderTitle)
                                .font(.holoEditorialSerifFixed(size: 22, bold: true))
                                .foregroundColor(.holoToolText)
                                .lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text(reminderBody)
                            .font(.system(size: 14))
                            .foregroundColor(.holoToolTextSecondary)
                            .lineSpacing(5)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 10)
                    }
                }
                .padding(.horizontal, 24)
            }

            Spacer(minLength: 16)

            VStack(spacing: 0) {
                HStack(spacing: 26) {
                    Button(action: onRecordAnother) {
                        Text("再记一件")
                            .font(.system(size: 14))
                            .foregroundColor(.holoToolTextSecondary)
                            .underline(color: .holoToolBorder)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HoloPressStyle())
                    .accessibilityIdentifier("onboarding.done.recordAnother")

                    if showsReminderPrimer {
                        Button(action: onSkipReminderAndEnter) {
                            Text("先不提醒，进入 Holo")
                                .font(.system(size: 14))
                                .foregroundColor(.holoToolTextSecondary)
                                .underline(color: .holoToolBorder)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(HoloPressStyle())
                        .accessibilityIdentifier("onboarding.done.skipReminder")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 6)

                Button(action: {
                    if showsReminderPrimer {
                        onAcceptReminder()
                    } else {
                        onSkipReminderAndEnter()
                    }
                }) {
                    Text(showsReminderPrimer ? String(localized: "好，提醒我") : String(localized: "进入 Holo"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.holoToolOnAction)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.holoToolAction)
                        )
                }
                .buttonStyle(HoloPressStyle())
                .accessibilityIdentifier(showsReminderPrimer ? "onboarding.done.acceptReminder" : "onboarding.done.enterHome")
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .holoContentColumn(maxWidth: 520, paintsBackground: false)
        .background(Color.holoToolBackground.ignoresSafeArea())
    }
}
