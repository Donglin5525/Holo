//
//  OnboardingGuideSheet.swift
//  Holo
//
//  新手引导 V6「如何使用 Holo」产品理念与模块说明页：
//  承接 WelcomeNoteSeed 的开发者自述与日常直录理念，介绍各模块如何配合，方便首次打开时快速读懂 Holo。
//

import SwiftUI

struct OnboardingGuideSheet: View {

    @Environment(\.dismiss) private var dismiss

    private struct ModuleGuideItem: Identifiable {
        let title: String
        let summary: String

        var id: String { title }
    }

    private var moduleItems: [ModuleGuideItem] {
        [
            ModuleGuideItem(
                title: String(localized: "想法"),
                summary: String(localized: "随手记下当下的念头，用 #标签 和 @引用 把相关的想法串起来。")
            ),
            ModuleGuideItem(
                title: String(localized: "待办"),
                summary: String(localized: "把要做的事记在这里，设好时间就会按时提醒你。")
            ),
            ModuleGuideItem(
                title: String(localized: "财务"),
                summary: String(localized: "随手记账、管账户、看预算，每笔钱花在哪儿都清清楚楚。")
            ),
            ModuleGuideItem(
                title: String(localized: "习惯"),
                summary: String(localized: "记录每天想坚持的小事，打卡看得见，慢慢攒出自己的节奏。")
            ),
            ModuleGuideItem(
                title: String(localized: "目标"),
                summary: String(localized: "定下想达成的目标，把相关的习惯、待办和进度连在一起看。")
            ),
            ModuleGuideItem(
                title: String(localized: "健康"),
                summary: String(localized: "开启苹果健康同步后，无论是 iPhone 计步，还是 Apple Watch、运动手环等设备写入的数据，Holo 都能结合你的睡眠和运动状态一起分析。")
            ),
            ModuleGuideItem(
                title: String(localized: "HoloAI"),
                summary: String(localized: "不用每次重新介绍自己——它会记住你的近况和长期变化，越聊越懂你。")
            ),
        ]
    }

    var body: some View {
        HoloSheetScaffold(
            title: String(localized: "如何使用 Holo"),
            onClose: { dismiss() }
        ) {
            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("写给第一次打开 Holo 的你")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.holoToolAction)
                            .padding(.top, 18)

                        Text("慢慢读，不用着急。")
                            .font(.holoEditorialSerifFixed(size: 26, bold: true))
                            .foregroundColor(.holoToolText)
                            .padding(.top, 6)

                        Text("有人这样记日子：\n细大必书，积玉碎金；\n一日不定几例，一事一条：\n所读何书，所见何人，所遇何事，\n皆日常直录——以记事为要，议论次之。")
                            .font(.system(size: 15))
                            .foregroundColor(.holoToolText)
                            .lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 14)

                        Text("别的 AI 读遍全世界，唯独没读过你。\nHolo 只读你写下的生活——越记越懂你。哪天它会冷不丁把你问住：你嘴上说无所谓的那件事，怎么写了十一回？")
                            .font(.system(size: 15))
                            .foregroundColor(.holoToolText)
                            .lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 14)

                        HoloHairlineDivider()
                            .padding(.vertical, 22)

                        Text("在 Holo 里可以记这些")
                            .font(.holoEditorialSerifFixed(size: 19, bold: true))
                            .foregroundColor(.holoToolText)

                        VStack(spacing: 0) {
                            ForEach(moduleItems) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title)
                                        .font(.system(size: 15.5, weight: .semibold))
                                        .foregroundColor(.holoToolText)

                                    Text(item.summary)
                                        .font(.system(size: 13.5))
                                        .foregroundColor(.holoToolTextSecondary)
                                        .lineSpacing(4)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 12)

                                if item.id != moduleItems.last?.id {
                                    HoloHairlineDivider()
                                }
                            }
                        }
                        .padding(.top, 10)

                        HoloHairlineDivider()
                            .padding(.vertical, 20)

                        Text("不用一次把所有功能都用起来——挑一件今天最顺手的小事记下，慢慢攒出属于你自己的人生数据库。")
                            .font(.system(size: 14))
                            .foregroundColor(.holoToolTextSecondary)
                            .lineSpacing(5)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 16)
                    }
                    .padding(.horizontal, 24)
                    .holoContentColumn(paintsBackground: false)
                }
                .clipped()

                HoloHairlineDivider()

                Button {
                    dismiss()
                } label: {
                    Text("知道了，去记第一件")
                        .holoText(.body)
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(Color.holoToolOnAction)
                        .background(
                            Capsule().fill(Color.holoToolAction)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoloPressStyle())
                .accessibilityIdentifier("onboarding.guide.start")
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, HoloSpacing.sm)
                .padding(.bottom, HoloSpacing.sm)
                .holoContentColumn(paintsBackground: false)
            }
        }
        .presentationDetents([.large])
        .presentationBackground(Color.holoToolBackground)
        #if !canImport(UIKit)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 620, idealHeight: 680)
        #endif
        .accessibilityIdentifier("onboarding.guide.sheet")
    }
}
