//
//  ChatDangerConfirmCard.swift
//  Holo
//
//  HoloAI 纸面红灯高危删除 / 彻底遗忘确认卡（2026-12-20 A+C 融合三态自动伸缩）：
//  - 待确认态：ChatFocusCardShell（印泥红眉条 + 紧凑内容 + 取消/停用/确认删除）
//  - 终态（已删除/已停用/已取消）：折叠为 34pt 无框灰字轻提示（已删除无假恢复按钮）
//

import SwiftUI

struct ChatDangerConfirmCard: View {
    let messageId: UUID
    let initialPayload: ChatAgentDangerConfirmPayload

    @State private var payload: ChatAgentDangerConfirmPayload
    @State private var isWorking = false
    @State private var errorMessage: String?

    init(messageId: UUID, payload: ChatAgentDangerConfirmPayload) {
        self.messageId = messageId
        self.initialPayload = payload
        _payload = State(initialValue: payload)
    }

    var body: some View {
        Group {
            switch payload.resolvedState {
            case .pending:
                pendingCard
            case .confirmed:
                ChatFoldedStatusRow(
                    text: payload.actionKind == .forgetMemory
                        ? String(localized: "已彻底遗忘 · \(payload.itemTitle)")
                        : String(localized: "已删除 · \(payload.itemTitle)（30 天回收站）")
                )
            case .disabled:
                ChatFoldedStatusRow(
                    text: String(localized: "已停用 · \(payload.itemTitle)")
                )
            case .cancelled:
                ChatFoldedStatusRow(
                    text: String(localized: "已取消 · \(payload.itemTitle)")
                )
            }
        }
        .onChange(of: initialPayload) { _, newValue in
            payload = newValue
        }
    }

    private var pendingCard: some View {
        ChatFocusCardShell(
            headerTitle: payload.kicker,
            headerTint: .holoToolError,
            borderColor: .holoToolError.opacity(0.65),
            headerBackground: .holoErrorLight,
            headerTrailing: {
                ChatFocusMetaLabel(text: String(localized: "不可直接撤回"))
            }
        ) {
            HStack(spacing: 8) {
                Text(payload.itemTitle)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(2)

                Spacer(minLength: 8)

                if let val = payload.itemValue, !val.isEmpty {
                    Text(val)
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolText)
                }
            }

            Text(payload.consequenceNote)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.holoToolTextSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoToolError)
            }

            ChatFocusActionBar(
                cancelTitle: String(localized: "取消"),
                adjustTitle: payload.allowDisableInstead ? String(localized: "改为停用") : nil,
                confirmTitle: payload.actionKind == .forgetMemory
                    ? String(localized: "彻底遗忘")
                    : String(localized: "确认删除"),
                confirmBackground: .holoToolError,
                confirmForeground: .white,
                isDisabled: isWorking,
                onCancel: { persistResolved(.cancelled) },
                onAdjust: { executeDisableMemory() },
                onConfirm: { executeConfirmedAction() }
            )
        }
    }

    // MARK: - 本地执行与终态持久化

    private func executeConfirmedAction() {
        isWorking = true
        errorMessage = nil
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await ChatAgentLocalWriteAdapter.executeConfirmedDangerAction(
                    action: payload.actionKind,
                    entityId: payload.entityId
                )
                persistResolved(.confirmed)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func executeDisableMemory() {
        isWorking = true
        errorMessage = nil
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await ChatAgentLocalWriteAdapter.executeDisableMemoryFromDangerCard(entityId: payload.entityId)
                persistResolved(.disabled)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func persistResolved(_ state: ChatAgentDangerConfirmPayload.ResolvedState) {
        var next = payload
        next.resolvedState = state
        payload = next
        if let json = next.toJSONString() {
            ChatMessageRepository.shared.patchExtractedDataKey(
                messageId,
                key: ChatAgentInteractiveCardKeys.dangerConfirm,
                value: json
            )
        }
    }
}
