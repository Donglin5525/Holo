//
//  ChatDangerConfirmCard.swift
//  Holo
//
//  HoloAI 纸面红灯高危删除 / 彻底遗忘确认卡（1:1 对齐 2026-12-17 交互原型）。
//  核心特性：
//  1. 替代纯文字来回二轮确认，不消耗额外对话积分，也不弹浮空系统确认框。
//  2. 点击「确认删除 / 改为停用 / 取消」直接本地执行并将终态持久化回聊天消息，重进页面保持终态。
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
        VStack(alignment: .leading, spacing: 11) {
            Text(payload.kicker)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(payload.resolvedState == .pending ? Color.holoToolError : Color.holoToolTextSecondary)

            HStack(spacing: 8) {
                Text(payload.itemTitle)
                    .font(.system(size: 14, weight: .regular))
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
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if payload.resolvedState == .pending {
                Text(payload.consequenceNote)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color.holoToolError)
            }

            footerActionRow
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 14)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    payload.resolvedState == .pending
                        ? Color.holoToolError.opacity(0.35)
                        : Color.holoToolBorder,
                    lineWidth: 0.75
                )
        }
        .onChange(of: initialPayload) { _, newValue in
            payload = newValue
        }
    }

    @ViewBuilder
    private var footerActionRow: some View {
        switch payload.resolvedState {
        case .pending:
            HStack(spacing: 8) {
                Button {
                    HapticManager.selection()
                    persistResolved(.cancelled)
                } label: {
                    Text(String(localized: "取消"))
                }
                .buttonStyle(.holoSecondary)
                .disabled(isWorking)

                if payload.allowDisableInstead {
                    Button {
                        HapticManager.selection()
                        executeDisableMemory()
                    } label: {
                        Text(String(localized: "改为停用"))
                    }
                    .buttonStyle(.holoSecondary)
                    .disabled(isWorking)
                }

                Spacer(minLength: 4)

                Button {
                    HapticManager.selection()
                    executeConfirmedAction()
                } label: {
                    Text(payload.actionKind == .forgetMemory
                         ? String(localized: "彻底遗忘")
                         : String(localized: "确认删除"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(Color.holoToolError, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isWorking)
            }

        case .confirmed:
            Text(payload.actionKind == .forgetMemory
                 ? String(localized: "已彻底遗忘这条记忆")
                 : String(localized: "已删除（可恢复记录保留在 30 天回收站）"))
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color.holoToolError)

        case .disabled:
            Text(String(localized: "已改为停用，后续回答不再参考"))
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color.holoToolTextSecondary)

        case .cancelled:
            Text(String(localized: "已取消，未做任何改动"))
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color.holoToolTextSecondary)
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
