//
//  HoloAIConsentSheet.swift
//  Holo
//
//  统一即时 AI 数据处理授权弹层（新手引导 V6 · P1）：
//  复用既有合规说明文案，按反 AI 味减法红线排版（纸底、衬线标题、无卡、细线分隔、一页一橙）。
//

import SwiftUI

struct HoloAIConsentSheet: View {

    let onGrant: () -> Void
    let onDecline: () -> Void

    @State private var showPrivacyPolicy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer().frame(height: HoloSpacing.xl)

                    Text("开启 AI 功能前，先向你说明")
                        .font(.holoEditorialSerifFixed(size: 28, bold: true))
                        .foregroundColor(.holoToolText)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("使用 HoloAI 对话、分析洞察、语音转文字，或自动整理想法时，为了完成这些功能，你本次输入的内容以及相关的财务、待办、习惯、想法、健康摘要或语音片段，会加密发送给第三方 AI 与语音服务处理。")
                        .font(.holoBody)
                        .foregroundColor(.holoToolTextSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, HoloSpacing.md)

                    HoloHairlineDivider()
                        .padding(.vertical, HoloSpacing.lg)

                    VStack(alignment: .leading, spacing: HoloSpacing.md) {
                        consentBullet(String(localized: "只发送完成当前功能所需的必要信息，不会把你的内容拿去做广告。"))
                        consentBullet(String(localized: "不开启也能正常使用记账、待办、习惯、目标和想法等所有本地记录功能。"))
                        consentBullet(String(localized: "随时可以在「设置 → HoloAI」里关闭授权，也可以单独关闭想法自动整理。"))
                    }

                    Button {
                        showPrivacyPolicy = true
                    } label: {
                        Text("查看隐私政策")
                            .font(.holoCaption)
                            .foregroundColor(.holoToolTextSecondary)
                            .underline()
                    }
                    .buttonStyle(.holoGhostInk)
                    .padding(.top, HoloSpacing.md)
                    .accessibilityLabel(String(localized: "查看隐私政策"))
                }
                .padding(.horizontal, HoloSpacing.xl)
                .padding(.bottom, HoloSpacing.lg)
            }

            VStack(spacing: HoloSpacing.xs) {
                Button(String(localized: "同意并开启"), action: onGrant)
                    .buttonStyle(.holoPrimaryFullWidth)
                    .accessibilityIdentifier("aiConsent.grant")
                Button(String(localized: "暂不开启"), action: onDecline)
                    .buttonStyle(.holoGhostInk)
                    .accessibilityIdentifier("aiConsent.decline")
            }
            .padding(.horizontal, HoloSpacing.xl)
            .padding(.top, HoloSpacing.sm)
            .padding(.bottom, HoloSpacing.lg)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color.holoToolBackground.ignoresSafeArea())
        .sheet(isPresented: $showPrivacyPolicy) {
            LegalDocumentSheet(documentType: .privacyPolicy)
        }
    }

    private func consentBullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: HoloSpacing.sm) {
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.holoToolAction)
                .frame(width: 16)
                .padding(.top, 3)

            Text(text)
                .font(.holoCaption)
                .foregroundColor(.holoToolTextSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
