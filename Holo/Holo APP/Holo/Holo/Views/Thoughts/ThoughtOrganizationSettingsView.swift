import SwiftUI
import CoreData

/// 想法模块的唯一设置入口；主题管理、标签管理与 AI 处理状态集中在此。
struct ThoughtOrganizationSettingsView: View {
    @AppStorage(ThoughtSemanticFeatureFlags.automaticKey) private var automatic = ThoughtSemanticFeatureFlags.automaticEnabled
    @AppStorage(ThoughtSemanticFeatureFlags.newTopicsKey) private var newTopics = true
    @AppStorage(ThoughtSemanticFeatureFlags.relatedKey) private var related = true
    private enum Destination: String, Identifiable {
        case topics, tags, index, clear, aiScope
        var id: String { rawValue }
    }
    @State private var destination: Destination?
    @State private var stats: ThoughtSemanticStore.IndexStats?
    @State private var granted = false
    @State private var busy = false
    @State private var message: String?
    @State private var discoveryMessage: String?
    /// 已开启「不参与 AI」的标签数（AI 参与范围入口行的右侧值）
    @State private var excludedTagCount = 0
    /// 成果视角计数：已归类笔记数与可见主题数（与工程视角的索引/队列数互补）
    @State private var classifiedCount = 0
    @State private var topicCount = 0
    /// 类别理解进度（2026-10-12 主题双通道 B4）：防「没做/没轮到」误判——
    /// 起草走慢速节拍，没有进度表达时装包数小时看不到定义会被当成没生效。
    @State private var briefStats: (count: Int, lastUpdatedAt: Date?)? = nil
    /// W3 脉络核对试点诊断（§1 表第 6 行）：三档状态 + 试点范围透明。
    /// 仅试点开启时展示这一组行，默认不可见（设置页不臃肿）。
    @State private var pilotStatus: FollowupPilotStatus? = nil
    @State private var pilotTopicName: String? = nil
    @State private var pilotRetryBusy = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        Toggle("AI 智能整理", isOn: $automatic)
                        .accessibilityIdentifier("thoughts.settings.automatic")
                    Toggle("自动形成新主题", isOn: $newTopics).disabled(!automatic)
                        .accessibilityIdentifier("thoughts.settings.newTopics")
                    Toggle("显示相关想法", isOn: $related).disabled(!automatic)
                        .accessibilityIdentifier("thoughts.settings.related")
                } header: { Text("智能整理") } footer: {
                    Text("随手记录时，Holo 根据想法内容归入已有主题，积累同一方向后自动形成新主题；这些功能默认开启，关闭后停止新的 AI 处理，已形成的主题和手动标签保留。处理时会将必要的脱敏正文和少量相关想法交给 AI 服务核对；需要你已授予 HoloAI 数据处理授权。")
                }
                // AI 参与范围：隐私边界控制，独立成区不埋进管理列表（2026-10-21 标签级 AI 排除）
                Section {
                    Button {
                        destination = .aiScope
                    } label: {
                        HStack {
                            Label("AI 分析范围", systemImage: "checkmark.shield")
                                .foregroundStyle(Color.primary)
                            Spacer()
                            Text(excludedTagCount > 0
                                 ? "\(excludedTagCount) 个标签已排除"
                                 : "未设置")
                                .font(ThoughtLayout.secondary)
                                .foregroundStyle(Color.holoTextSecondary)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.holoTextSecondary.opacity(0.6))
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("thoughts.settings.aiScope.open")
                } header: { Text("AI 参与范围") } footer: {
                    Text("有些标签下的想法，可以只属于你自己。标记后它们不参与任何 AI 归类与分析。")
                }
                // 小屏适配：内容管理是固定高度的高频入口，必须排在会随整理数据长高的
                // 「整理状态」之前——否则数据一多它就被推到折叠线以下，静止状态下页面
                // 看起来「到此为止」，管理入口像被裁掉。
                Section("内容管理") {
                    Button("主题管理") { destination = .topics }
                    Button("标签管理") { destination = .tags }
                    Button("设备智能索引与缓存") { destination = .index }
                }
                Section("整理状态") {
                    if !automatic { Text("已关闭自动处理") }
                    else if !granted {
                        NavigationLink("授权后开始整理") { AIDataProcessingConsentView() }
                    } else if let stats {
                        LabeledContent("已归类", value: "\(classifiedCount) 条想法 · \(topicCount) 个主题")
                        LabeledContent("已建立智能索引", value: "\(stats.activeItems) 条想法")
                        LabeledContent("整理进度", value: stats.unfinishedThoughts > 0
                                       ? "\(stats.unfinishedThoughts) 条想法待整理"
                                       : stats.failedJobs > 0 ? "\(stats.failedJobs) 项处理失败，可重试" : "全部处理完成")
                        if let last = stats.lastFinishedAt {
                            LabeledContent("最近整理", value: last.formatted(.relative(presentation: .named)))
                        } else if stats.activeItems == 0 {
                            Text("还没有开始整理，保持 App 打开会自动进行")
                                .font(ThoughtLayout.secondary).foregroundStyle(Color.holoTextSecondary)
                        }
                        // 类别理解（零打扰管线）：进度可见，等待期不再像「没生效」
                        if let briefStats {
                            if briefStats.count > 0 {
                                LabeledContent("类别理解",
                                               value: briefStats.lastUpdatedAt != nil
                                               ? "\(briefStats.count) 个主题已代写 · 最近 \(briefStats.lastUpdatedAt!.formatted(.relative(presentation: .named)))"
                                               : "\(briefStats.count) 个主题已代写")
                            } else {
                                LabeledContent("类别理解", value: "待起草（分类主题攒够 5 条想法后自动开始）")
                            }
                        }
                        // 等待原因只保留一条：与主题发现状态撞同一文案时去重，避免同句提示重复出现
                        if let reason = stats.waitingReason {
                            Text(ThoughtSemanticRetryPolicy.userMessage(for: reason))
                                .font(ThoughtLayout.secondary).foregroundStyle(Color.holoTextSecondary)
                        } else if newTopics, let discoveryMessage, discoveryMessage != ThoughtSemanticRetryPolicy.userMessage(for: stats.waitingReason ?? "") {
                            Text(discoveryMessage).font(ThoughtLayout.secondary).foregroundStyle(Color.holoTextSecondary)
                        }
                        Text("处理完成的想法不一定需要归类；只有原文支持具体主题时才会归入。")
                            .font(ThoughtLayout.secondary).foregroundStyle(Color.holoTextSecondary)
                    } else { Text("正在准备智能整理") }
                    // W3 脉络核对试点诊断：三档状态 + 手动重试 + 范围透明可关闭。
                    // 仅试点开启时可见（默认不占版面，遵守「设置页不臃肿」）。
                    if ThoughtSemanticFeatureFlags.followupPilotEnabled() {
                        LabeledContent("脉络核对试点", value: pilotStatusText)
                        LabeledContent("试点主题", value: pilotTopicName ?? "—")
                        Button("重试脉络核对") { retryFollowupPilot() }
                            .disabled(pilotRetryBusy)
                        Button("关闭脉络试点", role: .destructive) {
                            ThoughtSemanticFeatureFlags.setFollowupPilot(enabled: false, topicID: nil)
                        }
                    }
                    // 未授权/已关闭时这个按钮永远不可用，藏掉而不是灰着占一行
                    if automatic && granted {
                        Button("核对全部想法并重试失败项") {
                            busy = true
                            Task {
                                await ThoughtSemanticPipeline.shared.bootstrap()
                                if let store = await ThoughtSemanticPipeline.shared.store { try? await store.retryFailedJobs() }
                                await ThoughtAutomaticTopicDiscovery.shared.retryNow()
                                await ThoughtSemanticChangeFeed.shared.reconcileAllThoughts()
                                await refresh()
                                message = "已排入整理队列，返回后会继续处理。"
                                busy = false
                                Task { await ThoughtSemanticPipeline.shared.kickQueue() }
                            }
                        }.disabled(busy)
                        if let message { Text(message).font(ThoughtLayout.secondary).foregroundStyle(Color.holoTextSecondary) }
                    }
                }
                Section {
                    Button("清理想法数据") { destination = .clear }
                } footer: { Text("清理的数据进入最近删除，自动整理不会代替你删除想法。") }
                }
                .listRowBackground(Color.holoToolSurface)
            }
            .tint(.holoPrimary)
            .navigationTitle("想法设置")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（「完成」只是关闭，由 ✕ / Esc 承担）
            .holoMacSheetHeader(String(localized: "想法设置"))
            #else
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            #endif
            .holoSheetShell()
            .sheet(item: $destination) { target in
                switch target {
                case .topics: NavigationStack { TopicManagementView(topicRepository: TopicRepository(), thoughtRepository: ThoughtRepository()) }
                case .tags: ThoughtTagManagementView()
                case .index: NavigationStack { DeviceIntelligenceIndexView().holoSheetShell() }
                case .clear: ModuleClearSheet(module: .thought)
                case .aiScope: ThoughtAIScopeSettingsView()
                }
            }
            .task {
                while !Task.isCancelled {
                    await refresh()
                    do { try await Task.sleep(for: .seconds(5)) } catch { break }
                }
            }
            .onChange(of: automatic) { _, _ in ThoughtSemanticFeatureFlags.settingsChanged(); Task { await refresh() } }
            .onChange(of: newTopics) { _, _ in ThoughtSemanticFeatureFlags.settingsChanged() }
            .onChange(of: related) { _, _ in ThoughtSemanticFeatureFlags.settingsChanged() }
        }
    }
    @MainActor private func refresh() async {
        granted = HoloAIDataProcessingConsent.shared.isGranted
        if let store = await ThoughtSemanticPipeline.shared.store {
            stats = try? await store.indexStats()
            briefStats = try? await store.categoryBriefStats()
        }
        discoveryMessage = await ThoughtAutomaticTopicDiscovery.shared.statusMessage
        await refreshOutcomeCounts()
        await refreshFollowupPilotDiagnostics()
        excludedTagCount = ThoughtRepository().countExcludedTags()
    }

    // MARK: - W3 脉络核对试点诊断（§1 表第 6 行）

    private var pilotStatusText: String {
        switch pilotStatus {
        case .verified: return String(localized: "已核对")
        case .retryLater: return String(localized: "稍后重试")
        default: return String(localized: "等待整理")
        }
    }

    /// 试点状态与范围名（透明展示）；读取失败按「等待整理」口径显示，不额外报错。
    @MainActor private func refreshFollowupPilotDiagnostics() async {
        guard let scopeID = ThoughtSemanticFeatureFlags.followupPilotScope() else {
            pilotStatus = nil
            pilotTopicName = nil
            return
        }
        pilotStatus = try? await ThoughtFollowupProjection.pilotStatus(scopeID: scopeID)
        pilotTopicName = (try? TopicRepository().fetchTopicById(scopeID))?.title
    }

    /// 手动重试（§1 表第 6 行）：交由投影重置可重试任务，仍受每日核对上限约束。
    @MainActor private func retryFollowupPilot() {
        guard let scopeID = ThoughtSemanticFeatureFlags.followupPilotScope() else { return }
        pilotRetryBusy = true
        Task {
            try? await ThoughtFollowupProjection.requestRetry(scopeID: scopeID)
            await refresh()
            pilotRetryBusy = false
        }
    }

    /// 成果计数（已归类笔记/可见主题）。数据量在数百条级，直接投影统计。
    @MainActor private func refreshOutcomeCounts() async {
        let context = CoreDataStack.shared.viewContext
        let (classified, topics) = await context.perform {
            let request = Thought.fetchRequest()
            request.predicate = NSPredicate(format: "deletedAt == nil AND isArchived == NO")
            let thoughts = (try? context.fetch(request)) ?? []
            let classified = thoughts.filter {
                !ThoughtTopicLinkProjection.effectiveTopics(for: $0).filter(\.isVisibleTopic).isEmpty
            }.count
            let topicRequest = Topic.fetchRequest()
            let topics = ((try? context.fetch(topicRequest)) ?? []).filter(\.isVisibleTopic).count
            return (classified, topics)
        }
        classifiedCount = classified
        topicCount = topics
    }
}
