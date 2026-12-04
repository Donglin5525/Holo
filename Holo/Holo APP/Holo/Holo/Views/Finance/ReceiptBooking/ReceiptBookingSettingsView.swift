//
//  ReceiptBookingSettingsView.swift
//  Holo
//
//  图片快捷指令自动记账 · 设置与结果中心。
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import UserNotifications

struct ReceiptBookingSettingsView: View {
    var showsCloseButton: Bool = true

    @ObservedObject private var consent = HoloAIDataProcessingConsent.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    @State private var results: [ReceiptBookingResultStore.StoredResult] = []
    @State private var captureResults: [ScreenshotCaptureResultStore.StoredResult] = []
    @State private var draftCount = 0
    @State private var captureDraftCount = 0
    @State private var showReviewList = false
    @State private var showCaptureReviewList = false
    @State private var showAIConsent = false
    @State private var showBindingGuide = false
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @AppStorage("receiptShortcutNotificationsEnabled") private var notificationsEnabled = true
    @AppStorage("screenshotCapture.billEnabled") private var billCaptureEnabled = true
    @AppStorage("screenshotCapture.taskEnabled") private var taskCaptureEnabled = true
    @AppStorage("screenshotCapture.thoughtEnabled") private var thoughtCaptureEnabled = true
    @AppStorage("screenshotCapture.attachOriginalImage") private var attachOriginalImage = true
    @AppStorage("screenshotCapture.notificationsEnabled") private var captureNotificationsEnabled = true

    // 识图凭证自动归档（票根）
    @AppStorage(ReceiptBookingArchivePolicy.autoArchiveKey) private var autoArchiveEnabled = true
    @State private var receiptBookingCount = 0
    @State private var showPurgeReceiptsConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            if showsCloseButton {
                sheetHeader
            }
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.xl) {
                    hero

                    if !consent.isGranted {
                        consentSection
                    }
                    if captureDraftCount > 0 || draftCount > 0 {
                        reviewSection
                    }
                    setupSection
                    scopeSection
                    feedbackSection
                    attachmentSection
                    privacySection
                    if !captureResults.isEmpty {
                        captureResultsSection
                    }
                    if !results.isEmpty {
                        legacyResultsSection
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, HoloSpacing.lg)
                .padding(.bottom, 92)
            }
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        #if canImport(UIKit)
        .toolbar(showsCloseButton ? .hidden : .automatic, for: .navigationBar)
        #endif
        .navigationTitle(Text("截图捕捉"))
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            refresh()
            await refreshNotificationStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: .screenshotCaptureDidUpdate)) { _ in
            refresh()
        }
        .sheet(isPresented: $showReviewList, onDismiss: refresh) {
            ReceiptReviewListView()
        }
        .sheet(isPresented: $showCaptureReviewList, onDismiss: refresh) {
            ScreenshotCaptureReviewListView()
        }
        .sheet(isPresented: $showBindingGuide) {
            NavigationStack {
                ReceiptTriggerBindingGuideView()
            }
            .holoSheetWidth(.form)
        }
        .sheet(isPresented: $showAIConsent) {
            NavigationStack {
                AIDataProcessingConsentView()
            }
        }
        .holoBottomConfirm(
            isPresented: $showPurgeReceiptsConfirm,
            title: String(localized: "清理全部识图票根？"),
            message: String(localized: "只删除识图自动保存的票根照片，手动贴的票根和交易本身都不受影响。"),
            confirmTitle: String(localized: "清理 \(receiptBookingCount) 张识图票根")
        ) {
            let purged = (try? FinanceRepository.shared.purgeReceiptBookingReceipts()) ?? 0
            if purged > 0 {
                HoloToastCenter.shared.show(String(localized: "已清理 \(purged) 张识图票根"), type: .success)
            }
            refresh()
        }
    }

    // MARK: - 页面头（弹层态：圆形关闭钮 + 居中标题 + 发丝线，与「记一笔」同款）

    private var sheetHeader: some View {
        ZStack {
            Text("截图捕捉")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.holoToolText)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 0) {
                HoloIconButton(systemName: "xmark", title: "关闭", showsSurface: true) {
                    dismiss()
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, HoloSpacing.sm)
        .frame(minHeight: 52, maxHeight: 52)
        .overlay(alignment: .bottom) { HoloHairlineDivider() }
    }

    // MARK: - 区块

    private func sectionFootnote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color.holoToolTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, HoloSpacing.sm)
    }

    private var consentSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                showAIConsent = true
            } label: {
                HStack {
                    Text("开启 AI 图片识别")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                    Spacer()
                    HoloSettingsChevron()
                }
            }
            .buttonStyle(.plain)
            .padding(.vertical, HoloSpacing.sm)
            HoloHairlineDivider()
            sectionFootnote("图片识别需要 AI 数据处理授权；授权前快捷指令不会上传图片，也不会写入任何记录。")
        }
    }

    private var reviewSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloSectionHeader("需要你处理")
                .padding(.bottom, HoloSpacing.xs)
            if captureDraftCount > 0 {
                Button { showCaptureReviewList = true } label: {
                    reviewEntryRow(title: "待复核捕捉", count: captureDraftCount, showsDivider: draftCount > 0)
                }
                .buttonStyle(.plain)
            }
            if draftCount > 0 {
                Button { showReviewList = true } label: {
                    reviewEntryRow(title: "待复核账单", count: draftCount, showsDivider: true)
                }
                .buttonStyle(.plain)
            }
            sectionFootnote("未确认的复合图或存疑项不会自动落库，草稿与证据图会在 7 天后清理。")
        }
    }

    private func reviewEntryRow(title: String, count: Int, showsDivider: Bool) -> some View {
        HoloCardlessRow(showsDivider: showsDivider, verticalPadding: HoloSpacing.sm) {
            HStack(spacing: 10) {
                // 一处朱砂：有待处理才亮的小圆点
                Circle()
                    .fill(Color.holoToolAction)
                    .frame(width: 6, height: 6)
                Text(LocalizedStringKey(title))
                    .font(.system(size: 15))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Text("\(count)")
                    .font(.system(size: 15, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolText)
                HoloSettingsChevron()
            }
        }
    }

    private var setupSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloSectionHeader("1 分钟完成设置")
                .padding(.bottom, HoloSpacing.xs)

            HoloCardlessRow(verticalPadding: HoloSpacing.md) {
                setupStep(number: 1, title: "打开快捷指令", detail: "新建快捷指令，先加入“截屏”或“拍照”。")
            }
            HoloCardlessRow(verticalPadding: HoloSpacing.md) {
                setupStep(
                    number: 2,
                    title: "加入 Holo 动作",
                    detail: "搜“用 Holo 识别图片”加入，图片会自动接上。已配好“识别图片并记账”的老用户不受影响；想同时记待办和想法，把第 2 步换成“用 Holo 识别图片”即可。"
                )
            }
            Button {
                showBindingGuide = true
            } label: {
                HoloCardlessRow(showsDivider: false, verticalPadding: HoloSpacing.md) {
                    HStack(alignment: .top, spacing: 8) {
                        setupStep(number: 3, title: "绑定系统入口", detail: "在系统设置中绑到操作按钮、轻点背面或悬浮球。点这行看图文步骤。")
                        Spacer(minLength: 4)
                        HoloSettingsChevron()
                            .padding(.top, 3)
                    }
                }
            }
            .buttonStyle(.plain)

            Button {
                guard let url = URL(string: "shortcuts://") else { return }
                openURL(url)
            } label: {
                Text("打开快捷指令 App")
            }
            .buttonStyle(.holoPrimaryFullWidth)
            .padding(.top, HoloSpacing.sm)
        }
    }

    /// 开关用暖墨纸感开关 .holoPaper：系统开关的滑块恒为纯白，拿会随深浅色翻转的文字色当 tint，
    /// 深色模式下轨道与滑块撞成一片白，看不出开还是关（2026-12-04 东林实报）。
    private func toggleRow(_ title: LocalizedStringKey, isOn: Binding<Bool>, showsDivider: Bool = true) -> some View {
        HoloCardlessRow(showsDivider: showsDivider, verticalPadding: HoloSpacing.xs) {
            HStack {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.holoToolText)
                Spacer(minLength: 12)
                Toggle("", isOn: isOn)
                    .labelsHidden()
                    .toggleStyle(.holoPaper)
                    .accessibilityLabel(Text(title))
            }
        }
    }

    private var scopeSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloSectionHeader("识别范围与默认落点")
                .padding(.bottom, HoloSpacing.xs)
            toggleRow("账单凭证（安全时自动入账）", isOn: $billCaptureEnabled)
            toggleRow("任务与待办（自动落入收件箱）", isOn: $taskCaptureEnabled)
            toggleRow("想法与灵感（静默收藏并整理）", isOn: $thoughtCaptureEnabled, showsDivider: false)
            sectionFootnote("快捷指令默认自动判断，跟随这里开启的类型生效；关闭的类型不会自动写入。")
        }
    }

    private var feedbackSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloSectionHeader("运行反馈")
                .padding(.bottom, HoloSpacing.xs)
            toggleRow("完成后通知我", isOn: notificationBinding, showsDivider: notificationStatus == .denied)
            if notificationStatus == .denied {
                Button("前往系统设置开启通知") {
                    #if canImport(UIKit)
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    openURL(url)
                    #else
                    // macOS：系统设置面板路径，通知设置在系统设置 App 内
                    if let url = URL(string: "x-apple.systempreferences:com.apple.notifications") {
                        openURL(url)
                    }
                    #endif
                }
                .buttonStyle(.holoGhostAccent)
            }
            sectionFootnote("通知用于提示保存结果或长按改存/撤回。即使关闭，回到 Holo 顶部也有悬浮条提示。")
        }
    }

    private var attachmentSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloSectionHeader("附件与票根")
                .padding(.bottom, HoloSpacing.xs)
            toggleRow("任务与想法默认附原图", isOn: $attachOriginalImage)
            toggleRow("识图票根自动归档", isOn: $autoArchiveEnabled, showsDivider: receiptBookingCount > 0)
            if receiptBookingCount > 0 {
                Button("清理识图票根") {
                    showPurgeReceiptsConfirm = true
                }
                .font(.system(size: 15))
                .foregroundStyle(Color.holoToolError)
                .frame(minHeight: 44, alignment: .leading)
            }
            sectionFootnote("任务和想法默认压缩附带原图（随 iCloud 同步），方便回看取件码与聊天原话；账单票根仅保存财务消费凭证。")
        }
    }

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloSectionHeader("隐私")
                .padding(.bottom, HoloSpacing.xs)
            HoloCardlessRow(verticalPadding: HoloSpacing.sm) {
                privacyLine("仅复核项在本地暂存压缩图；确认、删除或 7 天到期后自动清理", icon: "lock.shield")
            }
            HoloCardlessRow(showsDivider: false, verticalPadding: HoloSpacing.sm) {
                privacyLine("图片、聊天原话与想法正文识别完即弃，绝不留存后端日志", icon: "photo.badge.checkmark")
            }
        }
    }

    private func privacyLine(_ text: LocalizedStringKey, icon: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(Color.holoToolTextSecondary)
                .frame(width: 20)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var captureResultsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloSectionHeader("最近捕捉结果")
                .padding(.bottom, HoloSpacing.xs)
            ForEach(Array(captureResults.enumerated()), id: \.element.id) { index, item in
                HoloCardlessRow(showsDivider: index < captureResults.count - 1, verticalPadding: HoloSpacing.sm) {
                    captureResultRow(item)
                }
            }
            sectionFootnote("成功保存的账单、待办与想法可在 10 分钟内直接撤销。")
        }
    }

    private var legacyResultsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloSectionHeader("记账专项历史")
                .padding(.bottom, HoloSpacing.xs)
            ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                HoloCardlessRow(showsDivider: index < results.count - 1, verticalPadding: HoloSpacing.sm) {
                    ReceiptBookingResultRow(result: result) {
                        refresh()
                    }
                }
            }
            sectionFootnote("原有“识别图片并记账”结果仍在此保留，10 分钟内可撤销。")
        }
    }

    private func captureResultRow(_ item: ScreenshotCaptureResultStore.StoredResult) -> some View {
        let canUndo = item.kind == .committed && Date().timeIntervalSince(item.createdAt) <= 10 * 60
        return HStack(alignment: .top, spacing: 10) {
            Text(captureKindLabel(item))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(captureKindColor(item))
                .padding(.horizontal, 7)
                .frame(height: 20)
                .overlay(Capsule().stroke(captureKindColor(item).opacity(0.5), lineWidth: 0.5))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(captureDisplayTitle(item))
                    .font(.system(size: 15))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(2)
                Text(DateFormatter.localizedString(from: item.createdAt, dateStyle: .short, timeStyle: .short))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            Spacer()
            if canUndo {
                Button("撤回") {
                    Task {
                        let ok = await ScreenshotCaptureCoordinator.shared.undo(resultID: item.id)
                        if ok {
                            HoloToastCenter.shared.show(String(localized: "已撤回该条捕捉结果"), type: .info)
                            refresh()
                        }
                    }
                }
                .font(.system(size: 14))
                .foregroundStyle(Color.holoToolError)
                .frame(minHeight: 44)
            }
        }
    }

    private func captureKindLabel(_ item: ScreenshotCaptureResultStore.StoredResult) -> String {
        if item.kind == .undone { return String(localized: "已撤回") }
        if item.kind == .rejected { return String(localized: "拒识") }
        if item.kind == .failed { return String(localized: "失败") }
        switch item.targetKind {
        case .task: return String(localized: "待办")
        case .thought: return String(localized: "想法")
        case .bill: return String(localized: "记账")
        case .mixed: return String(localized: "复合")
        case .none: return String(localized: "捕捉")
        }
    }

    private func captureKindColor(_ item: ScreenshotCaptureResultStore.StoredResult) -> Color {
        if item.kind == .undone || item.kind == .rejected { return .secondary }
        if item.kind == .failed { return .holoToolError }
        switch item.targetKind {
        case .task: return .holoToolInfo
        case .thought: return .holoToolAI
        case .bill, .mixed: return .holoToolAction
        case .none: return .secondary
        }
    }

    private func captureDisplayTitle(_ item: ScreenshotCaptureResultStore.StoredResult) -> String {
        if item.kind == .undone {
            return String(localized: "已撤回：\(item.title ?? item.summaryText ?? "")")
        }
        return item.summaryText ?? item.title ?? String(localized: "截图捕捉")
    }

    /// 无卡片刊头式开场：衬线一句话 + 说明 + 两枚状态小点
    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("按一下，生活就记好了")
                .font(.holoEditorialSerif(size: 26, bold: true))
                .foregroundStyle(Color.holoToolText)
                .fixedSize(horizontal: false, vertical: true)
            Text("触发操作按钮或敲背截屏：账单自动记账、安排直落收件箱、书摘静默存想法；拿不准的留给你确认。")
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                statusDot(title: consent.isGranted ? "识别已就绪" : "待开启识别", ready: consent.isGranted)
                statusDot(title: "安全时自动处理", ready: true)
            }
            .padding(.top, 2)
        }
    }

    private func statusDot(title: LocalizedStringKey, ready: Bool) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(ready ? Color.holoSuccess : Color.holoToolAction)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary)
        }
    }

    private func setupStep(number: Int, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.holoEditorialSerif(size: 22, bold: true))
                .foregroundStyle(Color.holoToolText)
                .frame(width: 20, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var notificationBinding: Binding<Bool> {
        Binding(
            get: {
                #if canImport(UIKit)
                notificationsEnabled && [.authorized, .provisional, .ephemeral].contains(notificationStatus)
                #else
                // ephemeral（App Clip）为 iOS 专属状态
                notificationsEnabled && [.authorized, .provisional].contains(notificationStatus)
                #endif
            },
            set: { enabled in
                if enabled {
                    Task {
                        let granted = await ReceiptBookingNotificationService.shared.requestAuthorizationIfNeeded()
                        notificationsEnabled = granted
                        captureNotificationsEnabled = granted
                        await refreshNotificationStatus()
                    }
                } else {
                    notificationsEnabled = false
                    captureNotificationsEnabled = false
                }
            }
        )
    }

    private func refresh() {
        results = ReceiptBookingResultStore.shared.loadResults()
        captureResults = ScreenshotCaptureResultStore.shared.loadResultsSync()
        draftCount = ReceiptBookingResultStore.shared.loadDrafts().count
        captureDraftCount = ScreenshotCaptureResultStore.shared.loadDraftsSync().count
        receiptBookingCount = FinanceRepository.shared.receiptBookingReceiptCount()
    }

    @MainActor
    private func refreshNotificationStatus() async {
        notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}
