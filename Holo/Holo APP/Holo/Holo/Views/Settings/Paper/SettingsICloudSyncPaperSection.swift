//
//  SettingsICloudSyncPaperSection.swift
//  Holo
//
//  iCloud 同步二级页纸本版（2026-12-02 R2 B5）：状态大字先行 + 副句 + 一个文字按钮；
//  上传/下载方向行作为排障二级信息；未登录时同步相关项自然隐藏而不是置灰。
//  旧 SettingsICloudSyncSection（HoloMac 仍在用）一字不改。
//

import SwiftUI
import CloudKit

struct SettingsICloudSyncPaperSection: View {
    @ObservedObject private var iCloudSyncStatus = ICloudSyncStatusService.shared

    @State private var refreshToast: String?
    @State private var showSyncDiagnostics = false
    @State private var showCloudRepullConfirm = false
    @State private var showCloudRepull = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                headline

                actionButton
                    .padding(.top, 10)

                if let refreshToast {
                    Text(refreshToast)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .padding(.top, 6)
                        .transition(.opacity)
                }

                if input.account != .noAccount {
                    HoloSectionLabel(text: "同步详情")
                        .padding(.top, 26)
                    HoloPropertyList {
                        directionRow(line: iCloudSyncStatus.exportStatusLine)
                        directionRow(line: iCloudSyncStatus.importStatusLine)
                    }
                }

                guidanceFootnotes

                HoloSectionLabel(text: "排障")
                    .padding(.top, 26)
                HoloPropertyList {
                    HoloPropertyRow(title: "同步诊断", action: { showSyncDiagnostics = true })
                        .accessibilityHint(Text("查看同步状态与最近的错误记录"))
                    if CloudKitRuntimeAvailability.isAvailable {
                        HoloPropertyRow(
                            title: "从 iCloud 重新拉取全部数据",
                            subtitle: "以云端数据为准覆盖本机（自动备份，可恢复）",
                            action: { showCloudRepullConfirm = true }
                        )
                    }
                }
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.top, 16)
            .padding(.bottom, 34)
            // 状态大字 / 「立即同步 ↔ 正在同步…」/ 刷新提示句：淡换，不硬切
            .animation(HoloAnimation.standard, value: refreshToast)
            .animation(HoloAnimation.standard, value: iCloudSyncStatus.isSyncing || iCloudSyncStatus.isRefreshing)
            .holoContentColumn(paintsBackground: false)
        }
        .onReceive(iCloudSyncStatus.$refreshToast) { toast in
            guard let toast else { return }
            refreshToast = toast
            Task {
                try? await Task.sleep(for: .seconds(3))
                refreshToast = nil
            }
        }
        .sheet(isPresented: $showSyncDiagnostics) {
            NavigationStack {
                SyncDiagnosticsView()
            }
            #if !canImport(UIKit)
            .frame(minWidth: 480, minHeight: 560)
            #endif
        }
        .alert("从 iCloud 重新拉取全部数据", isPresented: $showCloudRepullConfirm) {
            Button("取消", role: .cancel) {}
            Button("开始拉取", role: .destructive) {
                showCloudRepull = true
            }
        } message: {
            Text("本机当前数据将被删除，并用 iCloud 云端数据完整替换。开始前会自动备份本机数据，完成后可一键恢复。此过程需要保持网络连接，可能需要几分钟，期间不建议使用其他功能。")
        }
        #if canImport(UIKit)
        .fullScreenCover(isPresented: $showCloudRepull) {
            CloudRepullView()
                .task { await CloudRepullService.shared.start() }
        }
        #else
        .sheet(isPresented: $showCloudRepull) {
            CloudRepullView()
                .frame(minWidth: 520, minHeight: 640)
                .task { await CloudRepullService.shared.start() }
        }
        #endif
    }

    // MARK: - 状态数据

    private var input: SettingsRowValues.SyncInput {
        SettingsRowValues.SyncInput(
            isCloudKitAvailable: CloudKitRuntimeAvailability.isAvailable,
            hasError: iCloudSyncStatus.lastErrorMessage != nil,
            isSyncing: iCloudSyncStatus.isSyncing,
            isInitialSyncPending: iCloudSyncStatus.isInitialSyncPending,
            account: accountState
        )
    }

    private var accountState: SettingsRowValues.SyncAccount {
        switch iCloudSyncStatus.accountStatus {
        case .available: return .available
        case .noAccount: return .noAccount
        default: return .other
        }
    }

    // MARK: - 状态大字与副句

    private var headline: some View {
        let headline = SettingsRowValues.syncHeadline(input)
        let tone: HoloStatusHeadline.PaperHeadlineTone = switch headline.tone {
        case .normal: .normal
        case .muted: .muted
        case .problem: .problem
        }
        return HoloStatusHeadline(title: headline.title, detail: headlineDetail, tone: tone)
    }

    private var headlineDetail: String? {
        if !CloudKitRuntimeAvailability.isAvailable { return nil }
        if let message = iCloudSyncStatus.lastErrorMessage { return message }
        if iCloudSyncStatus.isSyncing { return String(localized: "正在把本机的最新记录同步到 iCloud。") }
        if iCloudSyncStatus.isInitialSyncPending {
            return String(localized: "同步尚未开始：请确认系统设置里 Holo 的 iCloud 开关已打开。")
        }
        switch accountState {
        case .available:
            return SettingsRowValues.syncLastTimeText(
                last: latestSyncDate,
                now: Date(),
                calendar: .current
            ).map { String(localized: "上次同步 \($0)") }
        case .noAccount:
            return String(localized: "数据目前只保存在这台设备上。登录后，普通记录会随 iCloud 在你的设备间同步。")
        case .other:
            return String(localized: "正在检查 iCloud 账号状态。")
        }
    }

    private var latestSyncDate: Date? {
        [iCloudSyncStatus.lastExportTime, iCloudSyncStatus.lastImportTime]
            .compactMap { $0 }
            .max()
    }

    // MARK: - 主操作

    @ViewBuilder
    private var actionButton: some View {
        if accountState == .noAccount {
            Button("去系统设置登录") { openSystemSettings() }
                .buttonStyle(.holoTextLink)
        } else if !CloudKitRuntimeAvailability.isAvailable {
            EmptyView()
        } else if iCloudSyncStatus.isRefreshing || iCloudSyncStatus.isSyncing {
            Text("正在同步…")
                .font(.system(size: 13.5))
                .foregroundStyle(Color.holoInkSoft)
                .frame(minHeight: HoloPaperMetrics.hitTarget)
        } else {
            Button("立即同步") {
                Task { await iCloudSyncStatus.requestManualSync() }
            }
            .buttonStyle(.holoTextLink)
        }
    }

    private func openSystemSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #else
        if let url = URL(string: "x-apple.systempreferences:com.apple.preferences.AppleIDPrefPane") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    // MARK: - 方向行与指引

    private func directionRow(line: ICloudSyncStatusService.DirectionStatusLine) -> some View {
        HoloPropertyRow(title: line.title, showsChevron: false) {
            if line.isInProgress {
                ProgressView().controlSize(.small)
            } else {
                Text(line.detail)
                    .foregroundStyle(line.hasError ? Color.holoToolError : Color.holoInkSoft)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    @ViewBuilder
    private var guidanceFootnotes: some View {
        if iCloudSyncStatus.isInitialSyncPending, accountState != .noAccount {
            HoloFootnote(
                text: iCloudSyncStatus.neverReceivedFromCloud
                    ? "本机数据已上传 iCloud，但从未收到过云端数据。如果你在其他设备也用 Holo，请检查那台设备的同步状态；正式版与开发版连的是两个不同的 iCloud 数据库，数据互不可见。"
                    : "请在 系统设置 → 顶部你的名字 → iCloud → 保存到 iCloud 中，确认 Holo 的开关已打开。"
            )
            .padding(.top, 16)
        }
        if iCloudSyncStatus.lastErrorIsQuota, iCloudSyncStatus.lastErrorMessage != nil {
            HoloFootnote(
                text: "如何恢复上传：数据已安全保存在本机。请前往 系统设置 → 顶部你的名字 → iCloud → 管理账户存储 清理空间；清理完成后系统会自动恢复上传，无需手动操作。"
            )
            .padding(.top, 16)
        }
    }
}

/// iCloud 同步推入二级页（带统一紧凑页头 HoloPageHeader 与边缘右滑返回）。
struct SettingsICloudSyncPaperPage: View {
    @Environment(\.dismiss) private var dismiss
    var showsBackButton = true

    var body: some View {
        VStack(spacing: 0) {
            HoloPageHeader(title: String(localized: "iCloud 同步"), style: .compact, onBack: showsBackButton ? { dismiss() } : nil, topInset: 8)
            SettingsICloudSyncPaperSection()
                .clipped()
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        #if canImport(UIKit)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .swipeBackToDismiss(isEnabled: showsBackButton, ignoreNavigationStack: true) { dismiss() }
    }
}
