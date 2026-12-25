//
//  PersonalView.swift
//  Holo
//
//  「个人」页面
//  个人档案
//

import SwiftUI

struct PersonalView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.holoContentWidth) private var personalContentWidth
    @ObservedObject private var profileService = HoloProfileService.shared
    @ObservedObject private var memorySettings = HoloMemorySettings.shared
    @ObservedObject private var growthService = HoloGrowthService.shared
    @ObservedObject private var entitlementState = HoloEntitlementState.shared
    @AppStorage(UserDisplayNameSettings.displayNameKey) private var userName: String = UserDisplayNameSettings.fallbackDisplayName

    let onPlanGoal: () -> Void
    let onOpenMemoryGallery: () -> Void
    let onOpenLinkedEntity: (DeepLinkTarget) -> Void
    @Binding var pendingGoalDetailId: UUID?
    /// 每周回顾深链信号：置 true 时在个人页内 push 回顾页（推送点击进来时由 HomeView 驱动）
    @Binding var pushWeeklyReviewOpen: Bool

    /// 自定义关闭动作（iPad v2 页面层传入：关层并把侧边栏切回「今天」）。
    /// 未传入（sheet / 主 tab 场景）时走系统 dismiss。
    let onClose: (() -> Void)?

    /// 记忆中心空态「去找 Holo 聊聊」：等个人页退场完成再发深链，避免跳转被关闭动画吞掉
    private func openChatFromMemoryCenter() {
        close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            onOpenLinkedEntity(.chat(prefill: nil))
        }
    }

    // 个人档案 sheet
    @State private var showProfileEditor = false
    @State private var showUserProfileEditor = false
    @State private var showSettings = false
    @State private var showGoalList = false
    @State private var showMemorySummaryCapsule = false
    @State private var showMemoryConfirmationQueue = false
    @State private var memoryInboxSnapshot = HoloMemoryInboxSnapshot(
        newMemoryCount: 0,
        pendingConfirmationCount: 0,
        hasUnreadMigrationSummary: false
    )
    /// 纸本版个人页「我的目标」右侧值：活跃目标数（.task / 目标数据变更通知里读，不在 body 查库）
    @State private var activeGoalCount = 0
    /// 纸本版「我的积累」推入
    @State private var showGrowth = false

    /// iPad 双栏纸本版右栏选中子页（默认「我的目标」，右栏永不留白）
    private enum PersonalSplitPane: String, Hashable {
        case goals, membership, memory, growth, weeklyReview, aiProfile, userProfile
    }
    @State private var selectedSplitPane: PersonalSplitPane = .goals

    /// 个人页纸本改版回退开关（内部，不暴露界面）
    private var usesPaperPage: Bool { HoloUIRollout.isPersonalV3Enabled() }

    private var isSplitLayout: Bool {
        HoloLayoutPolicy.isSplitReady(contentWidth: personalContentWidth)
    }

    init(
        onPlanGoal: @escaping () -> Void,
        onOpenMemoryGallery: @escaping () -> Void,
        onOpenLinkedEntity: @escaping (DeepLinkTarget) -> Void,
        pendingGoalDetailId: Binding<UUID?> = .constant(nil),
        pushWeeklyReviewOpen: Binding<Bool> = .constant(false),
        onClose: (() -> Void)? = nil
    ) {
        self.onPlanGoal = onPlanGoal
        self.onOpenMemoryGallery = onOpenMemoryGallery
        self.onOpenLinkedEntity = onOpenLinkedEntity
        self._pendingGoalDetailId = pendingGoalDetailId
        self._pushWeeklyReviewOpen = pushWeeklyReviewOpen
        self.onClose = onClose
    }

    /// 统一关闭入口
    private func close() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    var body: some View {
        Group {
            if usesPaperPage && isSplitLayout {
                paperSplitRoot
            } else {
                NavigationStack {
                    Group {
                        if usesPaperPage {
                            paperRoot
                        } else {
                            legacyRoot
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if showMemorySummaryCapsule, !memoryInboxSnapshot.isEmpty {
                            memorySummaryCapsule
                                .padding(HoloSpacing.md)
                        }
                    }
                    .animation(HoloAnimation.standard, value: showMemorySummaryCapsule)
                    .navigationDestination(isPresented: $showSettings) {
                        SettingsView(onReturnHome: { close() }, isPushed: true)
                    }
                    .navigationDestination(isPresented: $showProfileEditor) {
                        HoloProfileEditorView(isPushed: true)
                    }
                    .navigationDestination(isPresented: $showUserProfileEditor) {
                        UserProfileEditorView(isPushed: true)
                    }
                    .navigationDestination(isPresented: $showGoalList) {
                        GoalListView(
                            onPlanGoal: onPlanGoal,
                            onOpenLinkedEntity: onOpenLinkedEntity,
                            pendingGoalDetailId: $pendingGoalDetailId
                        )
                    }
                    // 每周回顾深链：周四晚回顾推送点击 → 打开个人页并直达回顾页
                    .navigationDestination(isPresented: $pushWeeklyReviewOpen) {
                        WeeklyReviewView()
                    }
                    .navigationDestination(isPresented: $showMemoryConfirmationQueue) {
                        MemoryConfirmationQueueView(
                            onRecordHandled: { _ in
                                Task { await refreshMemoryInbox(presentIfAllowed: false) }
                            },
                            onQueueDrained: {
                                Task { await refreshMemoryInbox(presentIfAllowed: false) }
                            },
                            isPushed: true
                        )
                    }
                }
            }
        }
        .onAppear {
            _ = profileService.loadProfile()
            if usesPaperPage { refreshActiveGoalCount() }
            if pendingGoalDetailId != nil {
                if isSplitLayout { selectedSplitPane = .goals } else { showGoalList = true }
            }
            if pushWeeklyReviewOpen, isSplitLayout {
                selectedSplitPane = .weeklyReview
                pushWeeklyReviewOpen = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .goalDataDidChange)) { _ in
            if usesPaperPage { refreshActiveGoalCount() }
        }
        .onChange(of: pendingGoalDetailId) { _, newValue in
            if newValue != nil {
                if isSplitLayout { selectedSplitPane = .goals } else { showGoalList = true }
            }
        }
        .onChange(of: pushWeeklyReviewOpen) { _, newValue in
            if newValue, isSplitLayout {
                selectedSplitPane = .weeklyReview
                pushWeeklyReviewOpen = false
            }
        }
        .task { await refreshMemoryInbox(presentIfAllowed: true) }
        .task { await HoloSubscriptionService.shared.refreshStatus() }
        .onReceive(NotificationCenter.default.publisher(for: .holoMemoryReceiptsDidChange)) { _ in
            Task { await refreshMemoryInbox(presentIfAllowed: false) }
        }
    }

    // MARK: - 身份与会员

    // MARK: 纸本版根层（2026-12-02 R2 A1 + 2026-12-04 iPad 双栏对齐）

    private static var isMac: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    /// iPad 宽屏与竖屏 834pt 双栏纸本个人页：左栏菜单 + 右栏直出子页
    private var paperSplitRoot: some View {
        let masterWidth = HoloLayoutPolicy.masterColumnWidth(forSplitWidth: personalContentWidth ?? 834)
        #if os(macOS)
        return HoloMacWorkspaceHeaderContainer(
            leading: {
                HoloMacHeaderTitle(title: String(localized: "个人"))
            },
            fallbackTrailing: { EmptyView() }
        ) {
            paperSplitColumns(masterWidth: masterWidth)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        #else
        return paperSplitColumns(masterWidth: masterWidth)
            .background(Color.holoToolBackground.ignoresSafeArea())
        #endif
    }

    private func paperSplitColumns(masterWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                // macOS：「个人」在窗口标题栏；设置在侧边栏（⌘,），左栏直接从内容开始，
                // 不再与右栏的子页刊头叠两个大标题
                #if !os(macOS)
                HoloPageHeader(
                    title: String(localized: "个人"),
                    style: .large,
                    onBack: nil,
                    topInset: 8
                ) {
                    HoloIconButton(systemName: "gearshape", title: "设置", showsSurface: true) {
                        HoloShortcutBus.shared.post(.openSettings)
                    }
                    .accessibilityIdentifier("personal.settings")
                }
                #endif

                ScrollView(showsIndicators: false) {
                    PersonalPaperPage(
                        memoryInboxSummary: memoryInboxSnapshot.summaryText,
                        activeGoalCount: activeGoalCount,
                        selectedSplitPaneId: selectedSplitPaneId,
                        onClose: close,
                        onOpenProfileEditor: { selectedSplitPane = .aiProfile },
                        onOpenUserProfileEditor: { selectedSplitPane = .userProfile },
                        onOpenGoalList: { selectedSplitPane = .goals },
                        membershipDestination: { AnyView(HoloMembershipCenterView()) },
                        memoryDestination: { AnyView(EmptyView()) },
                        onOpenMembership: { selectedSplitPane = .membership },
                        onOpenMemory: { selectedSplitPane = .memory },
                        onOpenGrowth: { selectedSplitPane = .growth },
                        onOpenWeeklyReview: { selectedSplitPane = .weeklyReview }
                    )
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.top, Self.isMac ? 16 : 6)
                    .padding(.bottom, HoloSpacing.md)
                }
                .clipped()
            }
            .frame(width: masterWidth)
            .background(Color.holoToolBackground.ignoresSafeArea())

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(width: 0.5)
                .ignoresSafeArea()

            NavigationStack {
                splitDetailView
            }
            .id(selectedSplitPane)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.holoToolBackground.ignoresSafeArea())
        }
    }

    private var selectedSplitPaneId: String {
        switch selectedSplitPane {
        case .goals: return "goals"
        case .membership: return "membership"
        case .memory: return "memory"
        case .growth: return "growth"
        case .weeklyReview: return "weeklyReview"
        case .aiProfile: return "aiProfile"
        case .userProfile: return "userProfile"
        }
    }

    @ViewBuilder
    private var splitDetailView: some View {
        switch selectedSplitPane {
        case .goals:
            GoalListView(
                onPlanGoal: onPlanGoal,
                onOpenLinkedEntity: onOpenLinkedEntity,
                pendingGoalDetailId: $pendingGoalDetailId,
                showsBackButton: false
            )
        case .membership:
            HoloMembershipCenterView(showsBackButton: false)
        case .memory:
            if HoloMemoryCenterRollout.isEnabled {
                HoloMemoryCenterView(showsBackButton: false, onOpenChat: openChatFromMemoryCenter)
            } else {
                PersonalMemorySettingsPaperView(showsBackButton: false, onOpenMemoryGallery: onOpenMemoryGallery)
            }
        case .growth:
            HoloGrowthView(showsBackButton: false, onOpenModule: { target in
                close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { onOpenLinkedEntity(target) }
            })
        case .weeklyReview:
            WeeklyReviewView(showsBackButton: false)
        case .aiProfile:
            HoloProfileEditorView(isPushed: true, showsBackButton: false)
        case .userProfile:
            UserProfileEditorView(isPushed: true, showsBackButton: false)
        }
    }

    private var paperRoot: some View {
        VStack(spacing: 0) {
            HoloPageHeader(
                title: String(localized: "个人"),
                style: .large,
                onBack: close,
                backSystemName: "xmark",
                backAccessibilityLabel: String(localized: "关闭个人页"),
                topInset: 8
            ) {
                HoloIconButton(systemName: "gearshape", title: "设置", showsSurface: true) {
                    showSettings = true
                }
                .accessibilityIdentifier("personal.settings")
            }

            ScrollView(showsIndicators: false) {
                PersonalPaperPage(
                    memoryInboxSummary: memoryInboxSnapshot.summaryText,
                    activeGoalCount: activeGoalCount,
                    onClose: close,
                    onOpenProfileEditor: { showProfileEditor = true },
                    onOpenUserProfileEditor: { showUserProfileEditor = true },
                    onOpenGoalList: { showGoalList = true },
                    membershipDestination: { AnyView(HoloMembershipCenterView()) },
                    memoryDestination: {
                        AnyView(
                            HoloMemoryCenterRollout.isEnabled
                                ? AnyView(HoloMemoryCenterView(onOpenChat: openChatFromMemoryCenter))
                                : AnyView(PersonalMemorySettingsPaperView(onOpenMemoryGallery: onOpenMemoryGallery))
                        )
                    },
                    onOpenGrowth: { showGrowth = true },
                    onOpenWeeklyReview: { pushWeeklyReviewOpen = true }
                )
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, 6)
                .padding(.bottom, HoloSpacing.md)
                // 通宵冲刺 D6（B-P1-1）：iPad 限宽居中为设置型阅读列；iPhone 直通
                .holoContentColumn(paintsBackground: false)
            }
            .clipped()
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        // 根层挂在 NavigationStack 内且不设 ignoreNavigationStack：
        // 仅栈内只有根页（count == 1）时右滑关闭个人页；push 子页后自动让位给子页返回手势。
        .swipeBackToDismiss { close() }
        #if canImport(UIKit)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .navigationDestination(isPresented: $showGrowth) {
            HoloGrowthView(onOpenModule: { target in
                close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { onOpenLinkedEntity(target) }
            })
        }
    }

    private func refreshActiveGoalCount() {
        Task { @MainActor in
            activeGoalCount = GoalRepository.shared.activeGoals().count
        }
    }

    // MARK: 旧版根层（回退开关关闭时使用，逐字保留）

    private var legacyRoot: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: HoloSpacing.lg) {
                identityHeader
                plusSection
                personalContentSection
                profileSection
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.vertical, HoloSpacing.md)
            // 通宵冲刺 D6（B-P1-1）：iPad 限宽居中为设置型阅读列；iPhone 直通
            .holoContentColumn(paintsBackground: false)
        }
        .background(Color.holoToolBackground)
        // 手势必须挂在 NavigationStack 内部：挂栈外时让位判断（沿响应链向上找
        // UINavigationController）恒失效，子页面 push 后右滑会把整个个人页连同
        // 子页一起关掉（2026-09-16 健康页睡眠详情同款事故，见 SwipeBackModifier 文档）。
        // 挂栈内后：根层右滑=关闭个人页；子页面（系统导航栏可见）push 时自动让位给系统返回。
        .swipeBackToDismiss { close() }
        .navigationTitle("个人")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: HoloToolbarPlacement.navLeading) {
                Button {
                    close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(minWidth: 44, minHeight: 44)
                    }
                .accessibilityLabel("关闭个人页")
            }
            ToolbarItem(placement: HoloToolbarPlacement.navTrailing) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("设置")
                .accessibilityIdentifier("personal.settings")
            }
        }
    }

    private var identityHeader: some View {
        Button {
            showUserProfileEditor = true
        } label: {
            HStack(spacing: HoloSpacing.md) {
                UserAvatarView(size: 64)
                    .fixedSize()
                VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                    Text(UserDisplayNameSettings.isDisplayNameSet(userName) ? userName : String(localized: "我的资料"))
                        .holoText(.sectionTitle)
                        .foregroundStyle(Color.holoToolText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("编辑头像与昵称")
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HoloSettingsChevron()
            }
            .padding(.vertical, HoloSpacing.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("personal.profile")
    }

    private var plusSection: some View {
        NavigationLink {
            HoloMembershipCenterView()
        } label: {
            PersonalMembershipCard(isPlusActive: entitlementState.isPlusActive)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("personal.membership")
    }

    // MARK: - 我的内容

    private var personalContentSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("我的内容")
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)

            VStack(spacing: 0) {
                Button {
                    showGoalList = true
                } label: {
                    entryLabel(icon: "target", title: "我的目标", subtitle: "查看目标与进展")
                }
                .accessibilityIdentifier("personal.goals")

                SettingsRowDivider()

                NavigationLink {
                    if HoloMemoryCenterRollout.isEnabled {
                        HoloMemoryCenterView(onOpenChat: openChatFromMemoryCenter)
                    } else {
                        PersonalMemorySettingsView(onOpenMemoryGallery: onOpenMemoryGallery)
                    }
                } label: {
                    entryLabel(
                        icon: "brain.head.profile",
                        title: "Holo 记住的你",
                        subtitle: memoryInboxSnapshot.isEmpty ? memoryStatusText : memoryInboxSnapshot.summaryText
                    )
                }
                .accessibilityIdentifier("personal.memory")

                SettingsRowDivider()

                NavigationLink {
                    HoloGrowthView(onOpenModule: { target in
                        close()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { onOpenLinkedEntity(target) }
                    })
                } label: {
                    entryLabel(icon: "leaf", title: "我的积累", subtitle: growthSummary)
                }
                .accessibilityIdentifier("personal.growth")

                SettingsRowDivider()

                // 每周回顾（2026-11-07 拍板）：本周足迹与上周同期对比，入口固定在
                // 「我的内容」末行，不挤 Holo Plus 卡（恒最顶）也不动前三行顺序
                NavigationLink {
                    WeeklyReviewView()
                } label: {
                    entryLabel(icon: "calendar", title: "每周回顾", subtitle: String(localized: "本周足迹与上周对比"))
                }
                .accessibilityIdentifier("personal.weeklyReview")
            }
            .buttonStyle(.plain)
            .holoSurface()
        }
    }

    private var growthSummary: String {
        guard let snapshot = growthService.snapshot else { return String(localized: "记录统计与成长里程碑") }
        return String(localized: "已记录 \(snapshot.recordedDays) 天 · 查看里程碑")
    }

    private var profileSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("让 Holo 了解你")
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)

            SettingsNavRow(
                icon: "person.text.rectangle",
                iconColor: .holoInfo,
                title: "个人档案",
                subtitle: profileService.hasProfile ? profileService.previewText : String(localized: "填写角色与偏好，让回复更贴合你"),
                value: profileService.hasProfile ? String(localized: "已填写") : nil
            ) {
                showProfileEditor = true
            }
            .holoSurface()
            .accessibilityIdentifier("personal.aiProfile")
        }
    }

    private func entryLabel(icon: String, title: String, subtitle: String) -> some View {
        HoloSettingsRow(icon: icon, title: title, subtitle: subtitle) {
            HoloSettingsChevron()
        }
        .padding(.horizontal, HoloSpacing.md)
        .padding(.vertical, HoloSpacing.xs)
    }

    private var memorySummaryCapsule: some View {
        HStack(spacing: HoloSpacing.xs) {
            Button {
                HoloMemoryReceiptStore.markWriteReceiptsRead()
                showMemorySummaryCapsule = false
                if !HoloMemoryAttentionPolicy.isDailyConfirmationInboxDisabled,
                   memoryInboxSnapshot.pendingConfirmationCount > 0 {
                    showMemoryConfirmationQueue = true
                } else {
                    // 收件箱下线后（含一次性首启说明）直达长廊，不再绕道确认队列。
                    DeepLinkState.shared.navigate(to: .memoryGallery(focusNewMemories: true))
                }
            } label: {
                Label(memoryInboxSnapshot.presentationText, systemImage: "brain.head.profile")
                    .holoText(.metadata)
                    .frame(minHeight: 44)
                    .foregroundColor(.holoToolText)
            }
            .buttonStyle(.plain)

            Button {
                HoloMemoryReceiptStore.markWriteReceiptsRead()
                showMemorySummaryCapsule = false
                Task { await refreshMemoryInbox(presentIfAllowed: false) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起记忆提示")
        }
        .padding(.leading, HoloSpacing.md)
        .padding(.trailing, HoloSpacing.xs)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(usesPaperPage ? Color.holoRuleStrong : Color.holoPrimary.opacity(0.2)))
        .frame(maxWidth: .infinity, alignment: .center)
    }

    @MainActor
    private func refreshMemoryInbox(presentIfAllowed: Bool) async {
        memoryInboxSnapshot = await HoloMemoryReceiptStore.inboxSnapshot()
        guard presentIfAllowed,
              !memoryInboxSnapshot.isEmpty,
              HoloMemoryReceiptStore.shouldPresentSummary() else { return }
        HoloMemoryReceiptStore.markSummaryPresented()
        showMemorySummaryCapsule = true
    }

    private var memoryStatusText: String {
        switch (memorySettings.automaticMemoryEnabled, memorySettings.memoryAssistedAnsweringEnabled) {
        case (true, true): return String(localized: "自动整理，并在回答中帮助理解你")
        case (true, false): return String(localized: "自动整理，回答时暂不使用")
        case (false, true): return String(localized: "不再新增，回答可使用已有记忆")
        case (false, false): return String(localized: "记忆功能已关闭")
        }
    }


}

#Preview {
    PersonalView(
        onPlanGoal: {},
        onOpenMemoryGallery: {},
        onOpenLinkedEntity: { _ in }
    )
}
