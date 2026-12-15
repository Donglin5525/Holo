import SwiftUI
import Combine
import StoreKit

// 「一个发现」弹窗（方向 A · 纸本手札 · 2026-12-14 东林拍板重构）：
// - 彻底移除旧版「等你确认」卡片与常驻说明书；
// - 统一消费共享理解底座 + DiscoveryInsightService；
// - 严格无卡纸本编排，空态直接落纸留白。

struct DiscoverySheetContent: View {
    @ObservedObject var viewModel: ChatViewModel

    var body: some View {
        DiscoveryReviewSheet(onClose: { viewModel.closeDiscoveryDetail() })
    }
}

struct DiscoveryReviewSheet: View {
    let onClose: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var consent = HoloAIDataProcessingConsent.shared
    @ObservedObject private var entitlement = HoloEntitlementState.shared

    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var refreshID = 0
    @State private var receipt: Receipt?
    @State private var actionTask: Task<Void, Never>?
    @State private var todayCard: DiscoveryTopicStore.QueuedCard?
    @State private var showsTodayEvidence = false
    @State private var healthNotice: DiscoveryInsightService.HealthNotice?
    @State private var showsPlusExplainer = false
    @State private var upgradeAfterExplainer = false
    @State private var showsArchive = false
    @State private var pickingClueId: String?

    struct Receipt: Equatable {
        enum Kind { case success, warning }
        var kind: Kind
        var text: String
    }

    private var enabledDomains: Set<HoloMemoryDomain> {
        guard consent.isGranted else { return [] }
        return DiscoverySettings.shared.memoryReviewDomains()
    }

    var body: some View {
        HoloSheetScaffold(title: "一个发现", onClose: onClose) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    if !consent.isGranted || enabledDomains.isEmpty {
                        DiscoveryEditorialEmptyView(style: .notEnabled, onOpenMemory: nil)
                    } else if isLoading && todayCard == nil && wallState == nil {
                        HoloInlineState(kind: .loading, message: "正在翻你最近的记录…")
                            .padding(.top, HoloSpacing.xl)
                            .accessibilityIdentifier("chat.discovery.review.loading")
                    } else if loadFailed && todayCard == nil && wallState == nil {
                        VStack(alignment: .leading, spacing: HoloSpacing.md) {
                            HoloInlineState(kind: .failure, message: "这次没能连上 Holo，记录暂时没翻完。")
                                .accessibilityIdentifier("chat.discovery.review.error")
                            Button("再试一次") { requestRefresh() }
                                .buttonStyle(.holoSecondary)
                                .accessibilityIdentifier("chat.discovery.review.retry")
                        }
                        .padding(.top, HoloSpacing.xl)
                    } else {
                        loadedContent
                    }

                    if let notice = healthNotice {
                        healthNoticeRow(notice)
                            .padding(.top, HoloSpacing.xl)
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, HoloSpacing.sm)
                .padding(.bottom, HoloSpacing.xl)
            }
        }
        .presentationDetents([.large])
        .onAppear { HoloProductAnalytics.shared.track(.discoveryReviewOpened, ["source": "capsule"]) }
        .task(id: refreshID) {
            await reload()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { requestRefresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .holoDiscoverySettingsDidChange)) { _ in requestRefresh() }
        .onReceive(NotificationCenter.default.publisher(for: .holoKnowledgeControlDidApply)) { _ in
            if actionTask == nil { requestRefresh() }
        }
        .onDisappear { actionTask?.cancel() }
        .sheet(isPresented: $showsPlusExplainer, onDismiss: presentPaywallIfRequested) {
            DiscoveryPlusExplainerSheet(
                latestTitle: DiscoveryInsightArchive.shared.latest?.title,
                monthlyPrice: HoloSubscriptionService.shared.products
                    .first(where: { $0.id == HoloSubscriptionProduct.plusMonthly.rawValue })?.displayPrice,
                onUpgrade: {
                    HoloProductAnalytics.shared.track(.discoveryTodayAction, ["action": "plus_explainer_upgrade"])
                    upgradeAfterExplainer = true
                    showsPlusExplainer = false
                },
                onClose: { showsPlusExplainer = false }
            )
        }
        .sheet(isPresented: $showsArchive) {
            DiscoveryInsightArchiveView(entries: DiscoveryInsightArchive.shared.entries, onClose: { showsArchive = false })
        }
    }

    // MARK: - 主内容区（今日发现 / 撞墙点名 / 空态 → 回执 → 往期收底）

    @ViewBuilder
    private var loadedContent: some View {
        if let receipt {
            DiscoveryReceiptBanner(receipt: receipt)
                .padding(.top, HoloSpacing.sm)
                .padding(.bottom, HoloSpacing.xs)
        }

        if let card = todayCard {
            DiscoveryInsightCardView(
                card: card,
                quotaTrailing: quotaTrailing,
                showsEvidence: $showsTodayEvidence,
                isDisabled: actionTask != nil,
                onConfirm: { applyV4Today(.confirm, card: card) },
                onInaccurate: { applyV4Today(.inaccurate, card: card) },
                onDefer: { applyV4Today(.defer, card: card) }
            )
            .padding(.top, HoloSpacing.sm)
        } else if let wallState {
            DiscoveryQuotaWallCard(
                state: wallState,
                onLearnPlus: openPlusExplainer,
                onPick: pick
            )
            .padding(.top, HoloSpacing.sm)
            .onAppear {
                HoloProductAnalytics.shared.track(.discoveryTodayAction, ["action": "quota_wall_shown", "state": wallStateLabel(wallState)])
            }
        } else {
            DiscoveryEditorialEmptyView(
                style: emptyStyle,
                onOpenMemory: {
                    onClose()
                    DeepLinkState.shared.navigate(to: .memoryGallery(focusNewMemories: false))
                }
            )
        }

        if archiveCount > 0 {
            HoloHairlineDivider()
                .padding(.top, 28)
            Button { showsArchive = true } label: {
                HStack {
                    Text("往期发现")
                        .font(.system(size: 14.5))
                        .foregroundStyle(Color.holoToolText)
                    Spacer()
                    Text("\(archiveCount) 件 ›")
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            .accessibilityIdentifier("chat.discovery.archive.entry")
        }
    }

    // MARK: - Plus 分层状态

    private var quotaTrailing: String? {
        let store = DiscoveryTopicStore.shared
        guard let snapshot = store.quotaSnapshot() else { return nil }
        if entitlement.isPlusActive || snapshot.isPlus {
            return "本周 \(snapshot.used) / \(snapshot.limit)"
        }
        if snapshot.used >= snapshot.limit {
            return "下一件：\(DiscoveryPlusCopy.resetText(snapshot.resetAt))"
        }
        return "免费版每周 \(DiscoveryPlusCopy.freeWeeklyLimit) 件"
    }

    private var wallState: DiscoveryWallState? {
        let store = DiscoveryTopicStore.shared
        let snapshot = store.quotaSnapshot()
        let resetText = DiscoveryPlusCopy.resetText(store.quotaWallUntil ?? snapshot?.resetAt)
        let clues = store.teasers()
        let isPlus = entitlement.isPlusActive
        if store.isInsightQuotaWalled() {
            if isPlus && snapshot?.isPlus != true { return .syncing }
            if isPlus { return .plusExhausted(limit: snapshot?.limit ?? DiscoveryPlusCopy.plusWeeklyLimit, resetText: resetText) }
            return .freeWalled(clues: clues, resetText: resetText)
        }
        guard isPlus, todayCard == nil, !clues.isEmpty,
              store.focusPicksToday() < DiscoveryTopicStore.focusPicksPerDay else { return nil }
        let remaining = snapshot?.remaining ?? DiscoveryPlusCopy.plusWeeklyLimit
        guard remaining > 0 else { return nil }
        return .plusPickable(clues: clues, remaining: remaining, pickingId: pickingClueId)
    }

    private var archiveCount: Int { DiscoveryInsightArchive.shared.entries.count }

    private var emptyStyle: DiscoveryEditorialEmptyView.Style {
        receipt != nil ? .doneToday
            : (DiscoveryTopicStore.shared.insightV2NoneWorthwhileToday() ? .nothingWorthSaying : .noneToday)
    }

    private func openPlusExplainer() {
        HoloProductAnalytics.shared.track(.discoveryTodayAction, ["action": "quota_wall_plus_tap"])
        showsPlusExplainer = true
    }

    private func pick(_ clue: DiscoveryTeaserClue) {
        guard pickingClueId == nil else { return }
        pickingClueId = clue.id
        receipt = nil
        HoloProductAnalytics.shared.track(.discoveryTodayAction, ["action": "focus_pick_tap"])
        Task {
            let outcome = await DiscoveryInsightService.requestFocused(clue: clue)
            pickingClueId = nil
            HoloProductAnalytics.shared.track(.discoveryTodayAction, ["action": "focus_pick_result", "outcome": "\(outcome)"])
            switch outcome {
            case .delivered:
                showsTodayEvidence = false
                todayCard = DiscoveryTopicStore.shared.todayCard()
            case .nothingWorthSaying:
                receipt = Receipt(kind: .success, text: "Holo 看了看，这件事暂时没什么值得说的。这次不算次数。")
            case .changed:
                receipt = Receipt(kind: .warning, text: "这件事的记录刚有变化，换一件试试。")
            case .limitReached:
                receipt = Receipt(kind: .warning, text: "今天先看到这里，明天再帮你看。")
            case .failed:
                receipt = Receipt(kind: .warning, text: "这次没看成，稍后再试一次。")
            }
        }
    }

    private func wallStateLabel(_ state: DiscoveryWallState) -> String {
        switch state {
        case .freeWalled(let clues, _): return clues.isEmpty ? "free_empty" : "free_clues"
        case .plusExhausted: return "plus_exhausted"
        case .plusPickable: return "plus_pickable"
        case .syncing: return "syncing"
        }
    }

    private func presentPaywallIfRequested() {
        guard upgradeAfterExplainer else { return }
        upgradeAfterExplainer = false
        HoloPlusActionCoordinator.shared.requirePlus(context: .discoveryInsightWeekly, resume: {
            await MainActor.run {
                DiscoveryTopicStore.shared.clearInsightQuotaWall()
                NotificationCenter.default.post(name: .holoDiscoverySettingsDidChange, object: nil)
            }
        })
    }

    // MARK: - 健康数据权限轻提示

    private func healthNoticeRow(_ notice: DiscoveryInsightService.HealthNotice) -> some View {
        Group {
            switch notice {
            case .noReadings:
                if HealthRepository.shared.hasRequestedPermission {
                    Text("最近没读到步数和睡眠，可以去 iPhone 自带的「健康」App 看看权限。")
                } else {
                    Text("连上健康数据，能多发现睡眠和步数的规律。")
                }
            case .waitingForUnlock:
                Text("有几条健康数据要等手机解锁才能读，解锁后这里会自动更新。")
            case .unavailable:
                Text("健康数据这次没读到，过会儿再打开看看。")
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.85))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("chat.discovery.review.health")
    }

    // MARK: - 加载与刷新

    private func requestRefresh() {
        loadFailed = false
        refreshID += 1
    }

    private func reload() async {
        // 先秒显本机队列里已有的今日卡，避免闪白。
        todayCard = DiscoveryTopicStore.shared.todayCard()
        if todayCard != nil { isLoading = false }
        guard consent.isGranted, !enabledDomains.isEmpty else {
            isLoading = false
            return
        }
        async let noticeTask = DiscoveryInsightService.checkHealthNotice()
        let outcome = await DiscoveryInsightService.refresh()
        healthNotice = await noticeTask
        guard !Task.isCancelled else { return }
        todayCard = DiscoveryTopicStore.shared.todayCard()
        loadFailed = (outcome == .failed && todayCard == nil)
        isLoading = false
        if let card = todayCard {
            HoloProductAnalytics.shared.track(.discoveryTodayShown, ["is_model_copy": card.isModelCopy ? "1" : "0"])
        }
    }

    // MARK: - 今日发现反馈（走画像回流桥）

    private enum InsightAction { case confirm, inaccurate, `defer` }

    private func applyV4Today(_ action: InsightAction, card: DiscoveryTopicStore.QueuedCard) {
        guard actionTask == nil else { return }
        let actionLabel = action == .confirm ? "confirm" : (action == .inaccurate ? "inaccurate" : "defer")
        HoloProductAnalytics.shared.track(.discoveryTodayAction, ["action": actionLabel, "version": "4"])
        receipt = nil
        actionTask = Task {
            defer { actionTask = nil }
            let outcome: DiscoveryInsightFeedbackBridge.Outcome
            switch action {
            case .confirm:
                outcome = DiscoveryInsightFeedbackBridge.confirm(card: card)
            case .inaccurate:
                outcome = DiscoveryInsightFeedbackBridge.reject(card: card)
            case .`defer`:
                outcome = DiscoveryInsightFeedbackBridge.deferCard(card: card)
            }
            switch outcome {
            case .confirmedPortrait, .createdPortrait:
                receipt = Receipt(kind: .success, text: "已记住，会写进「Holo 记住的你」。")
                HapticManager.success()
            case .rejected:
                receipt = Receipt(kind: .success, text: "好的，这个角度近期不会再提。")
                HapticManager.light()
            case .deferred:
                receipt = Receipt(kind: .success, text: "先放着，几天后再看。")
                HapticManager.light()
            case .unavailable:
                todayCard = DiscoveryTopicStore.shared.todayCard()
                receipt = Receipt(kind: .warning, text: "这条发现已更新，请再看一眼。")
                return
            case .persistenceFailed:
                receipt = Receipt(kind: .warning, text: "这次没保存成功，可以再试一次。")
                HapticManager.error()
                return
            }
            withAnimation(HoloAnimation.replayReveal) { todayCard = nil }
            await DiscoveryLocalService.shared.refresh()
        }
    }
}

// MARK: - 轻回执提示条（纸本浅暖底）

private struct DiscoveryReceiptBanner: View {
    let receipt: DiscoveryReviewSheet.Receipt

    var body: some View {
        Text(receipt.text)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(receipt.kind == .success ? Color.holoToolText : Color.holoToolWarning)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.holoToolInset)
            )
            .accessibilityIdentifier("chat.discovery.review.receipt")
    }
}

// MARK: - 纸本留白空态（无白卡、无大图标、克制衬线短句）

private struct DiscoveryEditorialEmptyView: View {
    enum Style {
        case noneToday, doneToday, notEnabled, nothingWorthSaying
    }

    let style: Style
    let onOpenMemory: (() -> Void)?

    private var title: String {
        switch style {
        case .noneToday: return "今天没有值得专门\n告诉你的事"
        case .doneToday: return "今天的都看完了"
        case .notEnabled: return "「一个发现」还没开启"
        case .nothingWorthSaying: return "今天没有值得专门\n告诉你的事"
        }
    }

    private var subtitle: String {
        switch style {
        case .noneToday:
            return "Holo 翻了一遍你最近的记录，节奏都挺平缓。宁缺毋滥，有真正值得留意的联系时再告诉你。"
        case .doneToday:
            return "有新的规律时，Holo 会再来问你。"
        case .notEnabled:
            return "开启并允许使用记录后，Holo 会定期翻看你的记录，把你没注意到的联系告诉你。"
        case .nothingWorthSaying:
            return "Holo 看了一遍最近的记录，没有值得专门打扰你的变化。这次不算次数。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(width: 28, height: 1.5)
                .padding(.bottom, 4)

            Text(title)
                .font(.holoEditorialSerifFixed(size: 22, bold: true))
                .foregroundStyle(Color.holoToolText)
                .lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true)

            Text(subtitle)
                .font(.system(size: 14.5))
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true)

            if style != .notEnabled, let onOpenMemory {
                Button(action: onOpenMemory) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("看看已经记住的 ›")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.holoToolText)
                        Rectangle()
                            .fill(Color.holoToolBorder)
                            .frame(height: 1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HoloPressStyle())
                .padding(.top, 4)
                .accessibilityIdentifier("chat.discovery.review.openMemory")
            }
        }
        .padding(.top, 64)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("chat.discovery.review.empty")
    }
}
