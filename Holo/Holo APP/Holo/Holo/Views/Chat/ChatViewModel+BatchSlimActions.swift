//
//  ChatViewModel+BatchSlimActions.swift
//  Holo
//
//  同轮多动作合并容器的批量确认 / 批量取消 / 已取消草稿重新打开。
//  复用 ChatViewModel 既有单卡确认与取消管线，保证每笔独立幂等落库：
//  部分失败时成功项剥壳落纸，失败项保留在容器内标红等待重试/调整。
//

import Foundation

extension ChatViewModel {

    /// 依次确认同轮所有待确认/失败卡片（单笔失败不影响同轮其余项落库）
    func confirmAllPendingCards(from message: ChatMessageViewData) {
        guard let batch = latestExecutionBatch(for: message.id) ?? message.executionBatch else { return }
        for item in batch.items where item.status == .skipped {
            let status = item.renderData?["confirmationStatus"] ?? ""
            guard status == "pending" || status == "failed" else { continue }
            switch item.intent {
            case .recordExpense, .recordIncome:
                confirmPendingTransaction(from: message, itemID: item.id)
            case .createTask, .updateTask, .deleteTask:
                confirmPendingTask(from: message, itemID: item.id)
            case .setBudget:
                confirmPendingBudget(from: message, itemID: item.id)
            case .createAnniversary:
                confirmPendingAnniversary(from: message, itemID: item.id)
            default:
                break
            }
        }
    }

    /// 取消同轮所有待确认/失败卡片
    func cancelAllPendingCards(from message: ChatMessageViewData) {
        guard let batch = latestExecutionBatch(for: message.id) ?? message.executionBatch else { return }
        for item in batch.items where item.status == .skipped {
            let status = item.renderData?["confirmationStatus"] ?? ""
            guard status == "pending" || status == "failed" else { continue }
            cancelPendingCard(from: message, intent: item.intent, itemID: item.id)
        }
    }

    /// 取消同轮某一张特定卡片
    func cancelPendingCard(from message: ChatMessageViewData, intent: AIIntent, itemID: String?) {
        switch intent {
        case .recordExpense, .recordIncome:
            cancelPendingTransaction(from: message, itemID: itemID)
        case .createTask, .updateTask, .deleteTask:
            cancelPendingTask(from: message, itemID: itemID)
        case .setBudget:
            cancelPendingBudget(from: message, itemID: itemID)
        case .createAnniversary:
            cancelPendingAnniversary(from: message, itemID: itemID)
        default:
            break
        }
    }

    /// 重新打开「已取消」的待确认草稿（仅限从未落库的草稿，绝不触碰已删除实体）
    func reopenCancelledCard(from message: ChatMessageViewData, itemID: String?) {
        guard let batch = latestExecutionBatch(for: message.id) ?? message.executionBatch,
              let target = batch.items.first(where: { item in
                  item.status == .skipped
                      && item.renderData?["confirmationStatus"] == "cancelled"
                      && (itemID == nil || item.id == itemID)
              }) else {
            return
        }
        persistConfirmationStatus(messageId: message.id, itemId: target.id, status: "pending")
    }
}
