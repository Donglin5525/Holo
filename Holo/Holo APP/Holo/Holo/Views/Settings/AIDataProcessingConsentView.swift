import SwiftUI

struct AIDataProcessingConsentView: View {
    @ObservedObject private var consent = HoloAIDataProcessingConsent.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showPrivacyPolicy = false
    /// true = 在外层导航栈内被推入（隐藏「完成」关闭按钮，由系统返回键接管）
    var isPushed = false
    var showsBackButton = true

    var body: some View {
        if isPushed && HoloUIRollout.isPersonalV3Enabled() {
            paperBody
        } else {
            legacyBody
        }
    }

    private var paperBody: some View {
        VStack(spacing: 0) {
            HoloPageHeader(title: String(localized: "AI 数据授权"), style: .compact, onBack: showsBackButton ? { dismiss() } : nil, topInset: 8)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HoloSectionLabel(text: "AI 数据处理授权")
                        .padding(.top, 12)
                    HoloPropertyList {
                        HoloPropertyRow(title: String(localized: "允许 HoloAI 处理必要数据"), showsChevron: false) {
                            Toggle("", isOn: consentBinding)
                                .labelsHidden()
                                .toggleStyle(.holoPaper)
                                .accessibilityLabel(Text("允许 HoloAI 处理必要数据"))
                        }
                    }
                    HoloFootnote(text: "开启后，使用相关 AI 功能所需的问题、想法正文及主题代表片段、财务与习惯及待办摘要、健康摘要或语音片段，会经 Holo 后端发送给第三方 AI 或语音服务处理。想法智能整理开启时，保存后会自动处理必要正文；可在想法设置中单独关闭。")
                        .padding(.top, 10)

                    HoloSectionLabel(text: "关闭后的影响")
                        .padding(.top, 26)
                    HoloFootnote(text: "HoloAI 对话、AI 洞察、自动整理和语音转文字将暂停；你的记账、习惯、待办及其他本地数据不会被删除。")

                    HoloPropertyList {
                        HoloPropertyRow(title: String(localized: "查看隐私政策")) {
                            showPrivacyPolicy = true
                        }
                    }
                    .padding(.top, 26)
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.bottom, 34)
                .holoContentColumn(paintsBackground: false)
            }
            .clipped()
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        #if canImport(UIKit)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        #if os(macOS)
        // Mac：已有带返回的纸本页头，只隐藏推入时长出的系统窗口工具栏与系统返回（否则盖住模块顶栏）
        .toolbar(.hidden, for: .windowToolbar)
        .navigationBarBackButtonHidden(true)
        #endif
        .swipeBackToDismiss(isEnabled: showsBackButton, ignoreNavigationStack: true) { dismiss() }
        .sheet(isPresented: $showPrivacyPolicy) {
            LegalDocumentSheet(documentType: .privacyPolicy)
        }
    }

    private var legacyBody: some View {
        Form {
            Group {
                Section {
                    Toggle("允许 HoloAI 处理必要数据", isOn: consentBinding)
                        .tint(.holoPrimary)
                } header: {
                    Text("AI 数据处理授权")
                } footer: {
                    Text("开启后，使用相关 AI 功能所需的问题、想法正文及主题代表片段、财务与习惯及待办摘要、健康摘要或语音片段，会经 Holo 后端发送给第三方 AI 或语音服务处理。想法智能整理开启时，保存后会自动处理必要正文；可在想法设置中单独关闭。")
                }

                Section("关闭后的影响") {
                    Text("HoloAI 对话、AI 洞察、自动整理和语音转文字将暂停；你的记账、习惯、待办及其他本地数据不会被删除。")
                        .foregroundColor(.holoTextSecondary)
                }

                Section {
                    Button("查看隐私政策") {
                        showPrivacyPolicy = true
                    }
                }
            }
            .listRowBackground(Color.holoToolSurface)
        }
        .holoFormSurface()
        .navigationTitle("HoloAI 数据授权")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        // Mac：弹层根页走纸本弹层头（「完成」只是关闭，由 ✕ / Esc 承担）；被推入时走纸本子页头
        .aiConsentMacChrome(isPushed: isPushed, title: String(localized: "HoloAI 数据授权"))
        #else
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        #endif
        .sheet(isPresented: $showPrivacyPolicy) {
            LegalDocumentSheet(documentType: .privacyPolicy)
        }
    }

    private var consentBinding: Binding<Bool> {
        Binding(
            get: { consent.isGranted },
            set: { $0 ? consent.grant() : consent.revoke() }
        )
    }
}

#if os(macOS)
fileprivate extension View {
    /// 旧版授权页在 Mac 上按呈现方式二选一：弹层根页用纸本弹层头，推入用纸本子页头
    @ViewBuilder
    func aiConsentMacChrome(isPushed: Bool, title: String) -> some View {
        if isPushed {
            holoMacSubpage(title)
        } else {
            holoMacSheetHeader(title)
        }
    }
}
#endif
