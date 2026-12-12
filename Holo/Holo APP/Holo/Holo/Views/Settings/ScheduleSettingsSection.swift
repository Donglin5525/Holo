//
//  ScheduleSettingsSection.swift
//  Holo
//
//  设置页「日历」区块：总开关 + 权限引导 + 来源日历勾选
//

import SwiftUI
#if canImport(UIKit)
#else
import AppKit
#endif
import EventKit

struct ScheduleSettingsSection: View {
    /// 二级页场景（2026-10-25 规整收进门）传 false：导航栏标题顶替组头，不再重复
    var showsSectionHeader: Bool = true

    @ObservedObject private var store = ScheduleStore.shared
    private let syncEngine = ScheduleSyncEngine.shared
    @State private var isRequestingPermission = false
    @State private var showPicker = false

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            if showsSectionHeader {
                HStack(spacing: HoloSpacing.sm) {
                    Image(systemName: "calendar")
                        .font(.system(size: 18))
                        .foregroundColor(.holoPrimary)

                    Text("日历")
                        .font(.holoBody)
                        .fontWeight(.semibold)
                        .foregroundColor(.holoToolText)

                    Spacer()

                    calendarEnableToggle
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: HoloSpacing.md) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("接入系统日历")
                                .font(.holoBody)
                                .foregroundColor(.holoToolText)
                            Text("开启后可在今天页和时间轴查看系统日历日程")
                                .holoText(.metadata)
                                .foregroundColor(.holoToolTextSecondary)
                        }

                        Spacer(minLength: 8)

                        calendarEnableToggle
                    }
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.vertical, 12)
                }
                .background(Color.holoToolSurface)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
            }

            if store.isEnabled {
                VStack(spacing: 0) {
                    permissionRow

                    if store.authorizationStatus == .fullAccess {
                        Divider().padding(.leading, HoloSpacing.md)

                        // 任务写入日历（二期）
                        taskSyncRow

                        Divider().padding(.leading, HoloSpacing.md)

                        // 来源日历勾选收进独立选择页，这里只留汇总入口
                        calendarSummaryRow
                    }
                }
                .background(Color.holoToolSurface)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
                .navigationDestination(isPresented: $showPicker) {
                    CalendarSourcePickerView()
                }
            }
        }
        .onAppear {
            store.loadCompletions()
            if store.isEnabled, store.authorizationStatus == .fullAccess {
                store.refreshCalendars()
                Task { await store.reloadActiveWindow() }
            }
        }
    }

    private var calendarEnableToggle: some View {
        Toggle("", isOn: Binding(
            get: { store.isEnabled },
            set: { enabled in
                Task {
                    if enabled {
                        await store.enable()
                    } else {
                        store.disable()
                    }
                }
            }
        ))
        .toggleStyle(.switch)
        .tint(.holoPrimary)
        .labelsHidden()
        .accessibilityLabel(Text("启用日历"))
    }

    private var taskSyncRow: some View {
        VStack(spacing: 6) {
            Toggle(isOn: Binding(
                get: { syncEngine.isTaskSyncEnabled },
                set: { enabled in
                    syncEngine.isTaskSyncEnabled = enabled
                    if enabled {
                        syncEngine.reconcileNow()
                    }
                }
            )) {
                HStack(spacing: HoloSpacing.md) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.holoPrimary)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("任务同步到日历")
                            .font(.holoBody)
                            .foregroundColor(.holoToolText)
                        Text("带时间段的任务自动写入专属「Holo」日历，手表和系统日历可见；改动双向同步")
                            .holoText(.metadata)
                            .foregroundColor(.holoToolTextSecondary)
                    }
                }
            }
            .toggleStyle(.switch)
            .tint(.holoPrimary)
            .padding(.horizontal, HoloSpacing.md)
            .padding(.vertical, 10)
        }
    }

    // MARK: - 权限行

    @ViewBuilder
    private var permissionRow: some View {
        switch store.authorizationStatus {
        case .fullAccess:
            HStack(spacing: HoloSpacing.md) {
                permissionIcon("checkmark.shield.fill", color: .holoSuccess)
                VStack(alignment: .leading, spacing: 2) {
                    Text("日历权限")
                        .font(.holoBody)
                        .foregroundColor(.holoToolText)
                    Text("已授权，可读取日程")
                        .holoText(.metadata)
                        .foregroundColor(.holoToolTextSecondary)
                }
                Spacer()
            }
            .padding(HoloSpacing.md)

        case .notDetermined:
            Button {
                guard !isRequestingPermission else { return }
                isRequestingPermission = true
                Task {
                    await store.requestAccessAgain()
                    isRequestingPermission = false
                }
            } label: {
                HStack(spacing: HoloSpacing.md) {
                    permissionIcon("hand.raised.fill", color: .holoPrimary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("申请日历权限")
                            .font(.holoBody)
                            .foregroundColor(.holoToolText)
                        Text("需要「完全访问」权限以读取日程")
                            .holoText(.metadata)
                            .foregroundColor(.holoToolTextSecondary)
                    }
                    Spacer()
                    if isRequestingPermission {
                        ProgressView()
                    } else {
                        Image(systemName: "chevron.right")
                            .holoText(.metadata)
                            .foregroundColor(.holoToolTextSecondary)
                    }
                }
                .padding(HoloSpacing.md)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isRequestingPermission)

        case .denied, .restricted, .writeOnly:
            // writeOnly（iOS 17「仅添加」）读不了日程，对读取功能等同被拒绝
            Button {
                openSystemSettings()
            } label: {
                HStack(spacing: HoloSpacing.md) {
                    permissionIcon("exclamationmark.shield.fill", color: .holoError)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("日历权限被拒绝")
                            .font(.holoBody)
                            .foregroundColor(.holoToolText)
                        Text("iOS 不再重复弹窗，点击前往系统设置开启")
                            .holoText(.metadata)
                            .foregroundColor(.holoToolTextSecondary)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .holoText(.metadata)
                        .foregroundColor(.holoPrimary)
                }
                .padding(HoloSpacing.md)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

        @unknown default:
            EmptyView()
        }
    }

    private func permissionIcon(_ name: String, color: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: HoloRadius.sm)
                .fill(color.opacity(0.1))
                .frame(width: 40, height: 40)
            Image(systemName: name)
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(color)
        }
    }

    private func openSystemSettings() {
        #if canImport(UIKit)
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
        #else
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    // MARK: - 来源日历汇总入口

    private var calendarSummaryRow: some View {
        Button {
            showPicker = true
        } label: {
            HStack(spacing: HoloSpacing.md) {
                ZStack {
                    RoundedRectangle(cornerRadius: HoloRadius.sm)
                        .fill(Color.holoToolInfo.opacity(0.1))
                        .frame(width: 40, height: 40)
                    Image(systemName: "eye")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.blue)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("显示的日历")
                        .font(.holoBody)
                        .foregroundColor(.holoToolText)
                    Text("勾选后才在 Holo 展示、供 AI 读取")
                        .holoText(.metadata)
                        .foregroundColor(.holoToolTextSecondary)
                }

                Spacer()

                Text("已选 \(store.availableCalendars.filter(\.isSelected).count)/\(store.availableCalendars.count)")
                    .holoText(.metadata)
                    .foregroundColor(.holoToolTextSecondary)

                Image(systemName: "chevron.right")
                    .holoText(.metadata)
                    .foregroundColor(.holoToolTextSecondary)
            }
            .padding(HoloSpacing.md)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
