//
//  OnboardingDoorsView.swift
//  Holo
//
//  新手引导 V6 首屏「选一扇门」：
//  严格按原型 1:1 落位（纸底、衬线标题、四行发丝线分隔、无卡无装饰图标、无橙色主按钮、平等「先逛逛」）。
//

import SwiftUI

struct OnboardingDoorsView: View {

    let onSelectDoor: (HoloProductAnalytics.OnboardingDoorKind) -> Void
    let onSkip: () -> Void

    @State private var showGuideSheet = false

    private struct DoorItem: Identifiable {
        let kind: HoloProductAnalytics.OnboardingDoorKind
        let title: String
        let hint: String
        let identifier: String

        var id: String { kind.rawValue }
    }

    private var doors: [DoorItem] {
        [
            DoorItem(
                kind: .thought,
                title: String(localized: "一句话"),
                hint: String(localized: "此刻在想什么，一句就够"),
                identifier: "onboarding.door.thought"
            ),
            DoorItem(
                kind: .task,
                title: String(localized: "一件待办"),
                hint: String(localized: "明天要做的一件事"),
                identifier: "onboarding.door.task"
            ),
            DoorItem(
                kind: .money,
                title: String(localized: "一笔钱"),
                hint: String(localized: "刚花的一笔，或者昨天的都行"),
                identifier: "onboarding.door.money"
            ),
            DoorItem(
                kind: .habit,
                title: String(localized: "一个习惯"),
                hint: String(localized: "想坚持的一件小事"),
                identifier: "onboarding.door.habit"
            ),
            DoorItem(
                kind: .goal,
                title: String(localized: "一个目标"),
                hint: String(localized: "最近想做成的一件事"),
                identifier: "onboarding.door.goal"
            ),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer().frame(height: 18)

                    Text("欢迎使用 Holo")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(.holoToolAction)
                        .accessibilityIdentifier("onboarding.welcome")

                    Text("今天想先记点什么？")
                        .font(.holoEditorialSerifFixed(size: 28, bold: true))
                        .foregroundColor(.holoToolText)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)

                    Text("把每天的小事随手放在这里，慢慢攒成自己的生活记录；时间久了，Holo 会帮你看清自己的变化。")
                        .font(.system(size: 14.5))
                        .foregroundColor(.holoToolTextSecondary)
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)

                    Button {
                        showGuideSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Text("如何使用 Holo")
                                .underline(color: .holoToolBorder)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.holoToolTextSecondary)
                                .accessibilityHidden(true)
                        }
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(.holoToolText)
                        .frame(minHeight: 38, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HoloPressStyle())
                    .accessibilityIdentifier("onboarding.guide")
                    .padding(.top, 4)

                    VStack(spacing: 0) {
                        HoloHairlineDivider()
                        ForEach(doors) { door in
                            doorRow(door)
                            HoloHairlineDivider()
                        }
                    }
                    .padding(.top, 12)
                }
                .padding(.horizontal, 24)
            }

            Spacer(minLength: 12)

            VStack(spacing: 0) {
                Button(action: onSkip) {
                    Text("先逛逛，之后再说")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.holoToolText)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoloPressStyle())
                .accessibilityIdentifier("onboarding.skip")

                Text("先放心用，用到提醒或 AI 时再问你。")
                    .font(.system(size: 11.5))
                    .foregroundColor(.holoToolTextSecondary.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .holoContentColumn(maxWidth: 520, paintsBackground: false)
        .background(Color.holoToolBackground.ignoresSafeArea())
        .sheet(isPresented: $showGuideSheet) {
            OnboardingGuideSheet()
        }
    }

    private func doorRow(_ door: DoorItem) -> some View {
        Button {
            onSelectDoor(door.kind)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(door.title)
                        .font(.holoEditorialSerifFixed(size: 21, bold: true))
                        .foregroundColor(.holoToolText)

                    Text(door.hint)
                        .font(.system(size: 13))
                        .foregroundColor(.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.holoToolBorder)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(door.identifier)
    }
}
