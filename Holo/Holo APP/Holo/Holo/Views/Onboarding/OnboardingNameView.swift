//
//  OnboardingNameView.swift
//  Holo
//
//  新手引导起名页：引导的最后一站，只做一件事——问 Holo 该怎么称呼用户。
//  记好页之后与「先逛逛」之后都会经过；名字可选，留空直接进入 Holo。
//

import SwiftUI

struct OnboardingNameView: View {

    @Binding var draft: String
    let onConfirm: () -> Void

    @FocusState private var isFieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("最后一步")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(.holoToolAction)
                        .accessibilityIdentifier("onboarding.name.eyebrow")

                    Text("希望 Holo 怎么称呼你？")
                        .font(.holoEditorialSerifFixed(size: 28, bold: true))
                        .foregroundColor(.holoToolText)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                        .accessibilityIdentifier("onboarding.name.title")

                    Text("首页的问候、今天的看板和分享卡上都会用它。不想填也没关系，直接进去就好。")
                        .font(.system(size: 14.5))
                        .foregroundColor(.holoToolTextSecondary)
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)

                    TextField("例如：小满", text: $draft)
                        .font(.holoEditorialSerifFixed(size: 24))
                        .foregroundColor(.holoToolText)
                        .focused($isFieldFocused)
                        .submitLabel(.done)
                        .onSubmit(onConfirm)
                        .frame(minHeight: 44)
                        .padding(.top, 28)
                        .accessibilityLabel(String(localized: "昵称"))
                        .accessibilityIdentifier("onboarding.name.field")

                    HoloHairlineDivider()
                        .padding(.top, 4)
                }
                .padding(.horizontal, 24)
                .padding(.top, 96)
            }

            Spacer(minLength: 16)

            Button {
                onConfirm()
            } label: {
                Text(trimmedDraft.isEmpty ? String(localized: "进入 Holo") : String(localized: "就叫这个"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.holoToolOnAction)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.holoToolAction)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            .accessibilityIdentifier("onboarding.name.confirm")
            .padding(.horizontal, 24)
            .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .holoContentColumn(maxWidth: 520, paintsBackground: false)
        .background(Color.holoToolBackground.ignoresSafeArea())
        .onAppear {
            // 等首屏淡入完成再弹键盘，避免键盘与页面转场同时进行
            DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0 : 0.35)) {
                isFieldFocused = true
            }
        }
    }
}

#Preview {
    OnboardingNameView(draft: .constant(""), onConfirm: {})
}
