//
//  AnniversaryChatCard.swift
//  Holo
//
//  纪念日创建卡片视图 —— 2026-12-20 A+C 融合三态自动伸缩
//

import SwiftUI

struct AnniversaryChatCard: View {

    let data: AnniversaryChatCardData
    var isDeleted: Bool = false
    var showsTopDivider: Bool = true
    var onTap: (() -> Void)?
    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?
    var onReopen: (() -> Void)? = nil

    var body: some View {
        Group {
            if isDeleted {
                ChatFoldedStatusRow(text: String(localized: "已删除 · \(data.title)"))
            } else if data.isCancelled {
                ChatFoldedStatusRow(
                    text: String(localized: "已取消 · \(data.title)"),
                    onReopen: onReopen
                )
            } else if data.requiresConfirmation || data.isFailed {
                ChatFocusCardShell(
                    headerTitle: data.isFailed ? String(localized: "纪念日创建失败") : String(localized: "纪念日待确认"),
                    headerTint: data.isFailed ? .holoToolError : .holoToolInfo,
                    borderColor: data.isFailed ? .holoToolError.opacity(0.65) : .holoToolBorder,
                    headerBackground: data.isFailed ? .holoErrorLight : .holoToolInset,
                    headerTrailing: {
                        ChatFocusMetaLabel(text: data.typeDisplayName)
                    }
                ) {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(data.title)
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundStyle(Color.holoToolText)
                                .lineLimit(1)

                            if let date = data.displayDate {
                                Text(date)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.holoToolTextSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if data.isFailed, let error = data.confirmationError, !error.isEmpty {
                        Text(error)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoToolError)
                    }

                    ChatFocusActionBar(
                        cancelTitle: data.isFailed ? nil : String(localized: "取消"),
                        confirmTitle: data.isConfirming ? String(localized: "正在创建…") : (data.isFailed ? String(localized: "重试") : String(localized: "确认")),
                        isDisabled: data.isConfirming,
                        onCancel: onCancel,
                        onConfirm: { onConfirm?() }
                    )
                }
            } else {
                ChatSlimReceiptRow(
                    dotColor: .holoToolInfo,
                    iconName: "calendar",
                    iconTint: .holoToolInfo,
                    title: data.title,
                    footerLeadingText: data.typeDisplayName,
                    footerTrailingText: String(localized: "纪念日"),
                    signals: confirmedSignals,
                    trailingText: data.displayDate ?? String(localized: "已创建"),
                    trailingColor: .holoToolInfo,
                    trailingIsMonospaced: true,
                    showsCheckmark: false,
                    showsTopDivider: showsTopDivider,
                    showsBottomDivider: true,
                    onTap: onTap
                )
            }
        }
        .accessibilityLabel(String(localized: "纪念日卡片：\(data.title)，\(data.displayDate ?? "")"))
    }

    private var confirmedSignals: [HoloStatusSignal] {
        var list: [HoloStatusSignal] = []
        let liveItem = data.anniversaryId
            .flatMap(UUID.init(uuidString:))
            .flatMap { AnniversaryRepository.shared.anniversary(by: $0) }

        let isLunar = liveItem?.isLunar ?? data.isLunar
        if isLunar {
            list.append(
                HoloStatusSignal(
                    id: "lunar",
                    priority: .p1Active,
                    tone: .info,
                    text: String(localized: "农历")
                )
            )
        }

        let reminderEnabled = liveItem?.reminderEnabled ?? data.reminderEnabled
        if reminderEnabled {
            let days = Int(liveItem?.reminderDaysBefore ?? Int16(data.reminderDaysBefore ?? 0))
            let label = days == 0
                ? String(localized: "当天提醒")
                : String(localized: "提前\(days)天")
            list.append(
                HoloStatusSignal(
                    id: "reminder",
                    priority: .p1Active,
                    tone: .info,
                    iconName: "bell",
                    text: label
                )
            )
        }

        let generateTask = liveItem?.generateTask ?? data.generateTask
        if generateTask {
            list.append(
                HoloStatusSignal(
                    id: "generateTask",
                    priority: .p1Active,
                    tone: .neutral,
                    text: String(localized: "自动建待办")
                )
            )
        }

        return list
    }
}
