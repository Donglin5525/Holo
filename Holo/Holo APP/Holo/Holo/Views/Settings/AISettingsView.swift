//
//  AISettingsView.swift
//  Holo
//
//  AI 设置页面
//  Provider 选择、API Key、模型配置、连接测试
//

#if DEBUG
import SwiftUI

struct AISettingsView: View {

    @StateObject private var viewModel = AIConfigViewModel()
    @ObservedObject private var dataProcessingConsent = HoloAIDataProcessingConsent.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showPromptRefreshed = false

    var body: some View {
        Form {
            Group {
                // Provider 选择
                providerSection

                // 数据处理授权
                dataProcessingConsentSection

                // API Key
                apiKeySection

                // 模型配置
                modelConfigSection

                // 连接测试
                testSection

                // Prompt 模板
                promptSection

                // 学习数据
                mappingSection

                // 危险操作
                dangerSection

                // Agent 调试（整个 AI 设置页仅存在于 Debug 构建）
                agentDebugSection
            }
            .listRowBackground(Color.holoToolSurface)
        }
        .holoFormSurface()
        .navigationTitle("AI 设置")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await viewModel.loadConfig()
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    Task {
                        await viewModel.saveConfig()
                        dismiss()
                    }
                }
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
        }
    }

    // MARK: - Agent Debug Section
    private var agentDebugSection: some View {
        Section {
            NavigationLink {
                HoloAgentDebugView()
            } label: {
                LabeledContent("Agent 调试入口", value: "内部")
            }
        } header: {
            Text("HoloAI Agent")
        } footer: {
            Text("本地优先 Agent 调试入口，仅在 Debug 构建显示。Agent 核心能力、记忆长廊结果与自动深挖均为产品默认能力，不提供用户开关。")
        }
    }

    // MARK: - Provider Section

    private var providerSection: some View {
        Section {
            ForEach(AIProviderType.allCases, id: \.self) { provider in
                Button {
                    viewModel.updateProvider(provider)
                } label: {
                    HStack {
                        Text(provider.displayName)
                            .foregroundColor(.holoTextPrimary)
                        Spacer()
                        if viewModel.selectedProvider == provider {
                            Image(systemName: "checkmark")
                                .foregroundColor(.holoPrimary)
                        }
                    }
                    .contentShape(Rectangle())
                }
            }
        } header: {
            Text("选择 AI 服务商")
        }
    }

    // MARK: - Data Processing Consent Section

    private var dataProcessingConsentSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { dataProcessingConsent.isGranted },
                set: { isOn in
                    if isOn {
                        dataProcessingConsent.grant()
                    } else {
                        dataProcessingConsent.revoke()
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("允许 AI 数据处理")
                        .font(.holoBody)
                        .foregroundColor(.holoTextPrimary)
                    Text("允许 Holo 将必要输入、上下文和语音片段通过后端转发给第三方 AI/语音服务处理")
                        .font(.system(size: 12))
                        .foregroundColor(.holoTextSecondary)
                }
            }
        } header: {
            Text("数据处理授权")
        } footer: {
            Text("关闭后，HoloAI 对话、AI 洞察、自动整理和语音转文字将停止调用外部 AI/语音服务；本地记录、查看和删除数据不受影响。")
                .font(.caption)
                .foregroundColor(.holoTextSecondary)
        }
        // 与 AI 数据授权弹窗同一 tint：同一开关在两处不应对立颜色
        .tint(.holoPrimary)
    }

    // MARK: - API Key Section

    private var apiKeySection: some View {
        Section {
            SecureField("API Key", text: $viewModel.apiKey)
                .font(.holoBody)
        } header: {
            Text("API Key")
        } footer: {
            Text("API Key 仅存储在设备 Keychain 中，不会上传到任何服务器")
                .font(.caption)
                .foregroundColor(.holoTextSecondary)
        }
    }

    // MARK: - Model Config Section

    private var modelConfigSection: some View {
        Section {
            if viewModel.selectedProvider == .custom {
                TextField("Base URL", text: $viewModel.customBaseURL)
                    .font(.holoBody)
                    #if canImport(UIKit)
                    .autocapitalization(.none)
                    #else
                    // macOS：无该修饰符
                    #endif
                    #if canImport(UIKit)
                    .keyboardType(.URL)
                    #endif

                TextField("模型名称", text: $viewModel.customModel)
                    .font(.holoBody)
                    #if canImport(UIKit)
                    .autocapitalization(.none)
                    #else
                    // macOS：无该修饰符
                    #endif
            }

            VStack(alignment: .leading) {
                Text("温度：\(String(format: "%.1f", viewModel.temperature))")
                    .font(.holoBody)
                Slider(value: $viewModel.temperature, in: 0...1, step: 0.1)
            }

            Stepper("最大 Token：\(viewModel.maxTokens)", value: $viewModel.maxTokens, in: 256...8192, step: 256)
                .font(.holoBody)
        } header: {
            Text("模型配置")
        }
    }

    // MARK: - Test Section

    private var testSection: some View {
        Section {
            Button {
                Task { await viewModel.testConnection() }
            } label: {
                HStack {
                    if viewModel.isTesting {
                        ProgressView()
                            .scaleEffect(0.8)
                    }
                    Text(viewModel.isTesting ? String(localized: "测试中...") : String(localized: "测试连接"))
                        .font(.holoBody)
                }
            }
            .disabled(viewModel.isTesting || viewModel.apiKey.isEmpty)

            if let result = viewModel.testResult {
                switch result {
                case .success(let message):
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundColor(.holoSuccess)
                case .failure(let message):
                    Label(message, systemImage: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundColor(.holoToolError)
                }
            }
        } header: {
            Text("连接测试")
        }
    }

    // MARK: - Prompt Section

    private var promptSection: some View {
        Section {
            ForEach(PromptManager.PromptType.allCases, id: \.self) { type in
                NavigationLink {
                    PromptEditorView(promptType: type)
                } label: {
                    HStack(spacing: HoloSpacing.md) {
                        Image(systemName: type.icon)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.holoPrimary)
                            .frame(width: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(type.displayName)
                                .font(.holoBody)
                                .foregroundColor(.holoTextPrimary)

                            Text(type.displayDescription)
                                .font(.system(size: 12))
                                .foregroundColor(.holoTextSecondary)
                        }

                        Spacer()

                        if PromptManager.shared.isCustomized(type) {
                            Text("已自定义")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.holoPrimary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.holoPrimary.opacity(0.1))
                                .cornerRadius(4)
                        }
                    }
                }
            }
        } header: {
            Text("Prompt 模板")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("自定义 AI 对话中使用的提示词模板")
                    .font(.caption)
                    .foregroundColor(.holoTextSecondary)

                Button {
                    HoloBackendPromptService.shared.clearCache()
                    PromptManager.shared.clearCache()
                    HapticManager.light()
                    HoloToastCenter.shared.show(
                        String(localized: "已刷新 Prompt 缓存，下次生成将使用最新版本"),
                        type: .success
                    )
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                        Text("刷新后端 Prompt 缓存")
                    }
                    .font(.caption)
                    .foregroundColor(.holoPrimary)
                }
            }
        }
    }

    // MARK: - Mapping Section

    private var mappingSection: some View {
        Section {
            NavigationLink {
                CategoryLearnedMappingView()
            } label: {
                HStack(spacing: HoloSpacing.md) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.holoPrimary)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "AI 记账记忆"))
                            .font(.holoBody)
                            .foregroundColor(.holoTextPrimary)

                        Text(String(localized: "记住商户分类规则与小票同款商品"))
                            .font(.system(size: 12))
                            .foregroundColor(.holoTextSecondary)
                    }

                    Spacer()

                    let count = CategoryLearnedMapping.totalRuleCount()
                        + ReceiptAIUserPreferenceStore.shared.totalAliasCount()
                    if count > 0 {
                        Text("\(count)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.holoPrimary)
                            .clipShape(Capsule())
                    }
                }
            }
        } header: {
            Text("学习数据")
        } footer: {
            Text("AI 根据你的确认记录分类规则与同款商品别名，下次自动匹配并合并统计")
                .font(.caption)
                .foregroundColor(.holoTextSecondary)
        }
    }

    // MARK: - Danger Section

    private var dangerSection: some View {
        Section {
            Button("删除 AI 配置", role: .destructive) {
                Task { await viewModel.deleteConfig() }
            }
        }
    }

}
#endif
