//
//  GoalChoiceChatCard.swift
//  Holo
//
//  目标歧义选择卡 —— 2026-12-20 A+C 融合三态自动伸缩
//

import SwiftUI

struct GoalChoiceChatCard: View {

    let data: GoalChoiceCardData
    var onSelect: ((GoalChoiceCandidate) -> Void)?
    var onCancel: (() -> Void)?
    var onReopen: (() -> Void)? = nil

    var body: some View {
        Group {
            if data.isCancelled {
                ChatFoldedStatusRow(
                    text: String(localized: "已取消 · \(data.actionLabel)"),
                    onReopen: onReopen
                )
            } else if data.requiresConfirmation || data.isFailed {
                ChatFocusCardShell(
                    headerTitle: data.isFailed ? String(localized: "目标选择失败") : String(localized: "请选择一个目标"),
                    headerTint: data.isFailed ? .holoToolError : .holoToolInfo,
                    borderColor: data.isFailed ? .holoToolError.opacity(0.65) : .holoToolBorder,
                    headerBackground: data.isFailed ? .holoErrorLight : .holoToolInset,
                    headerTrailing: {
                        ChatFocusMetaLabel(text: data.actionLabel)
                    }
                ) {
                    if let subject = data.subjectTitle, !subject.isEmpty {
                        Text(String(localized: "为「\(subject)」选择关联目标："))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                    }

                    if data.isFailed, let error = data.confirmationError, !error.isEmpty {
                        Text(error)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoToolError)
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(data.candidates.enumerated()), id: \.element.id) { index, candidate in
                            if index > 0 {
                                HoloHairlineDivider()
                            }
                            candidateRow(candidate)
                        }
                    }

                    HStack {
                        Spacer()
                        Button {
                            HapticManager.selection()
                            onCancel?()
                        } label: {
                            Text(String(localized: "取消"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .padding(.horizontal, 14)
                                .frame(height: 32)
                                .background(Color.holoToolInset, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(data.isConfirming)
                    }
                }
            } else {
                ChatSlimReceiptRow(
                    dotColor: .holoToolInfo,
                    iconName: "target",
                    iconTint: .holoToolInfo,
                    title: data.selectedGoalTitle ?? String(localized: "已完成"),
                    footerLeadingText: String(localized: "已\(data.actionLabel)"),
                    footerTrailingText: String(localized: "目标"),
                    trailingText: String(localized: "已完成"),
                    trailingColor: .holoToolSuccess,
                    trailingIsMonospaced: false,
                    showsCheckmark: false
                )
            }
        }
        .accessibilityLabel(String(localized: "目标选择卡片：\(data.actionLabel)"))
    }

    private func candidateRow(_ candidate: GoalChoiceCandidate) -> some View {
        Button {
            HapticManager.selection()
            onSelect?(candidate)
        } label: {
            HStack(spacing: HoloSpacing.sm) {
                Circle()
                    .fill(Color.holoToolInfo)
                    .frame(width: 5, height: 5)
                Text(candidate.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                Spacer()
                if data.isConfirming {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.65))
                }
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(data.isConfirming)
    }
}
