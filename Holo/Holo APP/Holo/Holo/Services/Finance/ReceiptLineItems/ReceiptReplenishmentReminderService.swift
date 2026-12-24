//
//  ReceiptReplenishmentReminderService.swift
//  Holo
//
//  购物小账 · 补货提醒安全协调器（iOS + Mac 共享核心）
//
//  设计约束：
//  1. 复用现有 TodoRepository + TodoNotificationService，零新建表；
//  2. 未经用户明确确认商品和时间（confirmed == false）绝不创建任务或排提醒；
//  3. 未指定具体钟点时默认设为当天上午 09:00（严禁落到半夜 00:00）；
//  4. 拒绝用已经过去的时间创建或改期补货提醒（杜绝已逾期/静默失效提醒）；
//  5. 同商品同日重复确认 → 返回 alreadyExists，绝不重复建任务或重复排通知；
//  6. 同商品不同日期已存在活跃补货提醒且 rescheduleConfirmed == false →
//     返回 conflictNeedsRescheduleConfirmation，绝不静默改期；
//  7. 真实核验通知授权与排程结果：授权拒绝不建任务；排程抛错立即回滚任务并反馈失败；
//  8. 支持买过新货后检测活跃旧提醒并提供确认完成/顺延闭环，以及多设备同步后自动重排与清理通知。
//

import Foundation
import CoreData
import UserNotifications

enum ReplenishmentNotificationAuthState: Sendable, Equatable {
    case authorized
    case denied
    case notDetermined
}

@MainActor
protocol ReplenishmentReminderNotificationScheduling {
    func authorizationState() async -> ReplenishmentNotificationAuthState
    func requestAuthorization() async -> Bool
    func schedule(for task: TodoTask, reminders: [TaskReminder]) async throws
    func cancel(for task: TodoTask) async
}

@MainActor
final class LiveReplenishmentReminderNotificationScheduler: ReplenishmentReminderNotificationScheduling {
    static let shared = LiveReplenishmentReminderNotificationScheduler()

    func authorizationState() async -> ReplenishmentNotificationAuthState {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .denied
        }
    }

    func requestAuthorization() async -> Bool {
        await TodoNotificationService.shared.requestAuthorization(source: .settings)
    }

    func schedule(for task: TodoTask, reminders: [TaskReminder]) async throws {
        // 同步刷新权限状态，避免 TodoNotificationService.isAuthorized 陈旧缓存误判
        let current = await authorizationState()
        guard current == .authorized else {
            TodoNotificationService.shared.isAuthorized = false
            TodoNotificationService.shared.isDenied = (current == .denied)
            throw TodoNotificationError.permissionDenied
        }
        TodoNotificationService.shared.isAuthorized = true
        TodoNotificationService.shared.isDenied = false
        try await TodoNotificationService.shared.scheduleReminder(for: task, reminders: reminders)
    }

    func cancel(for task: TodoTask) async {
        await TodoNotificationService.shared.cancelReminders(for: task)
    }
}

nonisolated struct ReplenishmentReminderRecord: Sendable, Equatable {
    let taskId: UUID
    let title: String
    let itemKey: String
    let dueDate: Date?
    let reminderDate: Date?
}

nonisolated struct FulfilledReplenishmentMatch: Sendable, Equatable {
    let existingReminder: ReplenishmentReminderRecord
    let purchasedItemName: String
    let purchasedAt: Date
    let promptMessage: String
}

nonisolated struct ReplenishmentSyncSummary: Sendable, Equatable {
    let scheduledCount: Int
    let cancelledCount: Int
    let skippedUnauthorized: Bool
}

// MARK: - 客户端强绑定补货提醒确认门控（不信任模型 confirmed: true）

nonisolated enum ReplenishmentPendingOperation: String, Codable, Sendable, Equatable {
    case create
    case reschedule
    case completeOrRollover
    case cancel
}

nonisolated struct PendingReplenishmentProposal: Codable, Sendable, Equatable {
    let proposalId: UUID
    let operation: ReplenishmentPendingOperation
    let itemName: String
    let normalizedItemKey: String
    let proposedDueDate: Date?
    let hasExplicitClockTime: Bool
    let existingTaskId: UUID?
    let offeredInTurnId: UUID
    let offeredAt: Date

    init(
        proposalId: UUID = UUID(),
        operation: ReplenishmentPendingOperation,
        itemName: String,
        normalizedItemKey: String,
        proposedDueDate: Date?,
        hasExplicitClockTime: Bool = false,
        existingTaskId: UUID? = nil,
        offeredInTurnId: UUID,
        offeredAt: Date = Date()
    ) {
        self.proposalId = proposalId
        self.operation = operation
        self.itemName = itemName
        self.normalizedItemKey = normalizedItemKey
        self.proposedDueDate = proposedDueDate
        self.hasExplicitClockTime = hasExplicitClockTime
        self.existingTaskId = existingTaskId
        self.offeredInTurnId = offeredInTurnId
        self.offeredAt = offeredAt
    }
}

nonisolated enum ReplenishmentGateDecision: Sendable, Equatable {
    case allowed(proposalId: UUID, autoGrantReschedule: Bool)
    case blockedSameTurn(message: String)
    case needsNewProposal(proposal: PendingReplenishmentProposal, status: String, message: String)
    case declinedByUser(proposalId: UUID, message: String)
    case topicChanged(proposalId: UUID, message: String)
    case proposalMismatch(reason: String, message: String)
    case replayBlocked(proposalId: UUID, message: String)
}

nonisolated enum ReplenishmentConfirmationGate {

    static func evaluate(
        action: String,
        requestedItemName: String,
        requestedDueDate: Date?,
        hasExplicitClockTime: Bool,
        currentUserInput: String?,
        currentTurnId: UUID,
        pendingProposal: PendingReplenishmentProposal?,
        consumedProposalIds: Set<UUID>,
        aliases: [String: String] = [:],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ReplenishmentGateDecision {
        let normalizedAction = action.lowercased()
        let cleanedItem = requestedItemName.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedKey = ReceiptReplenishmentReminderService.normalizedItemKey(for: cleanedItem, aliases: aliases)
        let targetOp = requiredOperation(for: normalizedAction)
        let resolvedRequestedDate = requestedDueDate.map {
            ReceiptReplenishmentReminderService.applyingDefaultDaytimeIfNeeded(
                $0,
                hasExplicitClockTime: hasExplicitClockTime,
                calendar: calendar
            ).date
        }

        // 1. 同轮禁止：本轮刚发出补货建议/提案，用户还没机会回复
        if let pending = pendingProposal, pending.offeredInTurnId == currentTurnId {
            return .blockedSameTurn(
                message: "本轮刚给出补货建议，用户还没看到并确认商品和时间——同一轮对话里不能自动创建或修改补货提醒。请先用文字向用户确认商品和日期，待下一轮确认后再执行。"
            )
        }

        // 2. 重放拦截：该提案已被消费执行过
        if let pending = pendingProposal, consumedProposalIds.contains(pending.proposalId) {
            return .replayBlocked(
                proposalId: pending.proposalId,
                message: "这条补货提醒确认已经执行过，不会重复创建。如需新的提醒，请先重新确认商品和时间。"
            )
        }

        // 3. 跳过建议直接调用 / 无前置待确认提案 → 登记待确认提案并拦截（无视模型传的 confirmed: true）
        guard let pending = pendingProposal else {
            let newProposal = PendingReplenishmentProposal(
                operation: targetOp,
                itemName: cleanedItem,
                normalizedItemKey: requestedKey,
                proposedDueDate: resolvedRequestedDate,
                hasExplicitClockTime: hasExplicitClockTime,
                offeredInTurnId: currentTurnId,
                offeredAt: now
            )
            let dueText = resolvedRequestedDate.map(formatProposalDate) ?? "待定日期"
            return .needsNewProposal(
                proposal: newProposal,
                status: "awaiting_user_confirmation",
                message: "尚未向用户展示并确认「\(cleanedItem)」（\(dueText)）的补货提醒。已记为待确认提案，请先用文字向用户确认商品和时间，待下一轮用户明确同意后再执行。"
            )
        }

        // 4. 校验真实用户输入（拒绝、改话题、无明确同意词）
        let trimmedInput = (currentUserInput ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerInput = trimmedInput.lowercased()

        // 仅当提案本身是「取消提醒」且用户回复同意词时，不算拒绝
        if pending.operation != .cancel && looksLikeUserDecline(lowerInput) {
            return .declinedByUser(
                proposalId: pending.proposalId,
                message: "用户已拒绝或暂不需要该补货提醒，未创建任何提醒。请尊重用户决定。"
            )
        }

        guard hasExplicitConfirmationIntent(lowerInput, for: pending.operation) else {
            if trimmedInput.isEmpty || looksLikeUnrelatedTopic(lowerInput, pendingItemName: pending.itemName) {
                return .topicChanged(
                    proposalId: pending.proposalId,
                    message: "本轮用户输入不是对该补货提醒的明确确认（可能已切换话题），旧提案已作废，未创建或修改提醒。"
                )
            }
            return .proposalMismatch(
                reason: "missing_explicit_confirmation",
                message: "未能从用户本轮原话中确认同意执行「\(pending.itemName)」补货提醒，暂未创建或修改。请先请用户明确确认商品和时间。"
            )
        }

        // 5. 操作绑定
        if !operationMatches(pending: pending.operation, action: normalizedAction) {
            return .proposalMismatch(
                reason: "operation_mismatch",
                message: "待确认操作与当前请求不一致（原提案为 \(pending.operation.rawValue)，当前请求为 \(normalizedAction)），已拦截。"
            )
        }

        // 6. 商品绑定（防模型偷换商品）
        if !requestedKey.isEmpty && !pending.normalizedItemKey.isEmpty && requestedKey != pending.normalizedItemKey {
            return .proposalMismatch(
                reason: "item_mismatch",
                message: "商品与待确认提案不一致（用户待确认的是「\(pending.itemName)」，当前请求为「\(cleanedItem)」），已拦截，未创建提醒。"
            )
        }

        // 7. 时间绑定（防模型偷换日期/钟点；仅当用户原话亲口给出新日期/时刻时才放行）
        if pending.operation == .create || pending.operation == .reschedule || (pending.operation == .completeOrRollover && resolvedRequestedDate != nil) {
            if let proposed = pending.proposedDueDate, let requested = resolvedRequestedDate {
                let sameDay = calendar.isDate(proposed, inSameDayAs: requested)
                let proposedComps = calendar.dateComponents([.hour, .minute], from: proposed)
                let requestedComps = calendar.dateComponents([.hour, .minute], from: requested)
                let sameClock = (!hasExplicitClockTime && !pending.hasExplicitClockTime)
                    || (proposedComps.hour == requestedComps.hour && proposedComps.minute == requestedComps.minute)

                if !(sameDay && sameClock) {
                    if !userInputExplicitlyMatchesDate(lowerInput, target: requested, hasExplicitClockTime: hasExplicitClockTime, reference: now, calendar: calendar) {
                        return .proposalMismatch(
                            reason: "date_mismatch",
                            message: "提醒时间与用户待确认时间不一致（原定 \(formatProposalDate(proposed))，请求为 \(formatProposalDate(requested))），且用户本轮未明确改期至该时间，已拦截。"
                        )
                    }
                }
            }
        }

        return .allowed(
            proposalId: pending.proposalId,
            autoGrantReschedule: pending.operation == .reschedule
        )
    }

    // MARK: - 辅助识别

    private static func requiredOperation(for action: String) -> ReplenishmentPendingOperation {
        switch action {
        case "complete": return .completeOrRollover
        case "delete", "cancel_replenishment": return .cancel
        default: return .create
        }
    }

    private static func operationMatches(pending: ReplenishmentPendingOperation, action: String) -> Bool {
        switch pending {
        case .create, .reschedule:
            return action == "create" || action == "update"
        case .completeOrRollover:
            return action == "complete"
        case .cancel:
            return action == "delete" || action == "cancel_replenishment"
        }
    }

    static func looksLikeUserDecline(_ lowerInput: String) -> Bool {
        guard !lowerInput.isEmpty else { return false }
        let declineTokens = [
            "不用了", "不用", "算了", "不需要", "别提醒", "不要提醒", "不要", "先不", "先不用",
            "暂不", "放弃", "不设", "不建", "不用建", "不用设", "没必要",
            "skip", "cancel", "no thanks", "don't remind", "do not remind"
        ]
        if declineTokens.contains(where: { lowerInput.contains($0) }) {
            return true
        }
        let trimmed = lowerInput.trimmingCharacters(in: CharacterSet(charactersIn: "。！!.,，？? \t\n"))
        return trimmed == "不" || trimmed == "否" || trimmed == "no" || trimmed == "nope"
    }

    static func hasExplicitConfirmationIntent(_ lowerInput: String, for operation: ReplenishmentPendingOperation) -> Bool {
        guard !lowerInput.isEmpty else { return false }
        // 若用户在提问，视为尚未拍板
        let trimmed = lowerInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("？") || trimmed.hasSuffix("?") {
            return false
        }
        var tokens = [
            "好的", "好呀", "好啊", "好吧", "行吧", "可以", "没问题", "确认", "同意", "嗯", "行", "ok", "okay", "yes", "sure", "confirm",
            "提醒我", "帮我提醒", "设个提醒", "建吧", "定吧", "就按", "照这个", "安排上", "加上吧"
        ]
        switch operation {
        case .reschedule:
            tokens.append(contentsOf: ["改期", "改到", "换到", "调整到", "推迟到", "移到"])
        case .completeOrRollover:
            tokens.append(contentsOf: ["标记完成", "完成了", "已完成", "关闭", "划掉", "顺延", "延到", "推到"])
        case .cancel:
            tokens.append(contentsOf: ["取消掉", "删掉", "删除", "移除", "撤掉", "取消提醒", "确认取消"])
        case .create:
            break
        }
        let bare = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "。！!.,， \t\n"))
        if bare == "好" || bare == "对" || bare == "是" {
            return true
        }
        return tokens.contains(where: { lowerInput.contains($0) })
    }

    private static func looksLikeUnrelatedTopic(_ lowerInput: String, pendingItemName: String) -> Bool {
        let itemLower = pendingItemName.lowercased()
        if !itemLower.isEmpty && lowerInput.contains(itemLower) {
            return false
        }
        return !hasExplicitConfirmationIntent(lowerInput, for: .create)
    }

    /// 校验用户原话中是否明确写出了目标日期（以及若显式传钟点，是否一致）。
    static func userInputExplicitlyMatchesDate(
        _ lowerInput: String,
        target: Date,
        hasExplicitClockTime: Bool,
        reference: Date,
        calendar: Calendar = .current
    ) -> Bool {
        let targetComps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: target)
        guard let tMonth = targetComps.month, let tDay = targetComps.day else { return false }

        var dateMatched = false
        // 1. 匹配「1月3日」「1月3号」「01-03」「1/3」
        let cnPattern = #"(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]?"#
        if let regex = try? NSRegularExpression(pattern: cnPattern),
           let m = regex.firstMatch(in: lowerInput, range: NSRange(lowerInput.startIndex..<lowerInput.endIndex, in: lowerInput)),
           let mr = Range(m.range(at: 1), in: lowerInput),
           let dr = Range(m.range(at: 2), in: lowerInput),
           let um = Int(lowerInput[mr]), let ud = Int(lowerInput[dr]) {
            dateMatched = (um == tMonth && ud == tDay)
        }
        if !dateMatched {
            let slashPattern = #"(?:(\d{4})[-/])?(\d{1,2})[-/](\d{1,2})"#
            if let regex = try? NSRegularExpression(pattern: slashPattern),
               let m = regex.firstMatch(in: lowerInput, range: NSRange(lowerInput.startIndex..<lowerInput.endIndex, in: lowerInput)),
               let mr = Range(m.range(at: 2), in: lowerInput),
               let dr = Range(m.range(at: 3), in: lowerInput),
               let um = Int(lowerInput[mr]), let ud = Int(lowerInput[dr]) {
                dateMatched = (um == tMonth && ud == tDay)
            }
        }
        if !dateMatched {
            if lowerInput.contains("后天"), let d = calendar.date(byAdding: .day, value: 2, to: reference) {
                dateMatched = calendar.isDate(d, inSameDayAs: target)
            } else if lowerInput.contains("明天"), let d = calendar.date(byAdding: .day, value: 1, to: reference) {
                dateMatched = calendar.isDate(d, inSameDayAs: target)
            } else if lowerInput.contains("今天") {
                dateMatched = calendar.isDate(reference, inSameDayAs: target)
            }
        }
        guard dateMatched else { return false }

        if hasExplicitClockTime, let tHour = targetComps.hour {
            let colonPattern = #"(\d{1,2}):(\d{2})"#
            if let regex = try? NSRegularExpression(pattern: colonPattern),
               let m = regex.firstMatch(in: lowerInput, range: NSRange(lowerInput.startIndex..<lowerInput.endIndex, in: lowerInput)),
               let hr = Range(m.range(at: 1), in: lowerInput),
               let minr = Range(m.range(at: 2), in: lowerInput),
               var uh = Int(lowerInput[hr]), let umin = Int(lowerInput[minr]) {
                if (lowerInput.contains("下午") || lowerInput.contains("晚上")) && uh < 12 { uh += 12 }
                return uh == tHour && umin == (targetComps.minute ?? 0)
            }
            let cnTimePattern = #"(\d{1,2})\s*[点时](?:\s*(半|\d{1,2}\s*分?))?"#
            if let regex = try? NSRegularExpression(pattern: cnTimePattern),
               let m = regex.firstMatch(in: lowerInput, range: NSRange(lowerInput.startIndex..<lowerInput.endIndex, in: lowerInput)),
               let hr = Range(m.range(at: 1), in: lowerInput),
               var uh = Int(lowerInput[hr]) {
                var umin = 0
                if m.range(at: 2).location != NSNotFound, let minr = Range(m.range(at: 2), in: lowerInput) {
                    let s = String(lowerInput[minr]).replacingOccurrences(of: "分", with: "").trimmingCharacters(in: .whitespaces)
                    umin = (s == "半") ? 30 : (Int(s) ?? 0)
                }
                if (lowerInput.contains("下午") || lowerInput.contains("晚上")) && uh < 12 { uh += 12 }
                return uh == tHour && umin == (targetComps.minute ?? 0)
            }
        }
        return true
    }

    private static func formatProposalDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
}

nonisolated enum ReplenishmentReminderOutcome: Sendable, Equatable {
    case applied(record: ReplenishmentReminderRecord, rescheduled: Bool, summary: String)
    case awaitingConfirmation(itemName: String, dueDate: Date?, message: String)
    case needsClarification(message: String)
    case pastDateRejected(itemName: String, requestedDate: Date, message: String)
    case alreadyExists(existing: ReplenishmentReminderRecord, message: String)
    case conflictNeedsRescheduleConfirmation(existing: ReplenishmentReminderRecord, requestedDate: Date, message: String)
    case permissionDenied(itemName: String, message: String)
    case scheduleFailed(itemName: String, message: String)
    case completed(record: ReplenishmentReminderRecord, nextRecord: ReplenishmentReminderRecord?, message: String)
    case cancelled(record: ReplenishmentReminderRecord, message: String)
    case notFound(itemName: String, message: String)
}

@MainActor
enum ReceiptReplenishmentReminderService {

    static let markerPrefix = "[补货提醒:"
    static let defaultMorningHour = 9

    /// 归一化商品键（支持用户确认别名，确保「咖啡豆」「咖啡豆 500g」查重一致）
    nonisolated static func normalizedItemKey(
        for rawName: String,
        aliases: [String: String] = [:]
    ) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let tempItem = ReceiptLedgerItem(
            id: UUID(),
            transactionId: UUID(),
            rawName: trimmed,
            normalizedName: trimmed,
            brand: nil,
            merchant: nil,
            specText: nil,
            standardAmount: nil,
            standardUnit: nil,
            displayUnitWord: nil,
            quantity: 1,
            listAmount: 0,
            paidAmount: 0,
            categoryId: nil,
            categoryName: nil,
            attributeTags: [],
            needsReview: false,
            reviewHint: nil,
            purchasedAt: Date()
        )
        return ReceiptItemIdentityMatcher.identity(for: tempItem, aliases: aliases).variantKey
    }

    nonisolated static func markerTag(for itemKey: String) -> String {
        "\(markerPrefix)\(itemKey)]"
    }

    nonisolated static func extractItemKey(from description: String?) -> String? {
        guard let description, let start = description.range(of: markerPrefix) else { return nil }
        guard let end = description[start.upperBound...].firstIndex(of: "]") else { return nil }
        let key = String(description[start.upperBound..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    /// 若用户未指定具体钟点（且时间处于当天 00:00），默认调整至当天上午 09:00
    nonisolated static func applyingDefaultDaytimeIfNeeded(
        _ date: Date,
        hasExplicitClockTime: Bool,
        calendar: Calendar = .current
    ) -> (date: Date, defaultedToMorning: Bool) {
        guard !hasExplicitClockTime else { return (date, false) }
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        if (comps.hour ?? 0) == 0 && (comps.minute ?? 0) == 0 {
            let adjusted = calendar.date(
                bySettingHour: defaultMorningHour,
                minute: 0,
                second: 0,
                of: date
            ) ?? date
            return (adjusted, true)
        }
        return (date, false)
    }

    static func findActiveReminder(
        forItemKey itemKey: String,
        in todoRepo: TodoRepository
    ) -> TodoTask? {
        guard !itemKey.isEmpty else { return nil }
        let tag = markerTag(for: itemKey)
        todoRepo.loadActiveTasks()
        return todoRepo.activeTasks.first { task in
            !task.deletedFlag && !task.completed && !task.archived && (task.desc?.contains(tag) == true)
        }
    }

    static func createOrCheckReminder(
        itemName: String,
        dueDate: Date?,
        reminderDate: Date? = nil,
        note: String? = nil,
        confirmed: Bool,
        rescheduleConfirmed: Bool = false,
        hasExplicitClockTime: Bool = false,
        aliases: [String: String]? = nil,
        now: Date = Date(),
        todoRepo: TodoRepository? = nil,
        scheduler: (any ReplenishmentReminderNotificationScheduling)? = nil,
        calendar: Calendar = .current
    ) async -> ReplenishmentReminderOutcome {
        let repo = todoRepo ?? .shared
        let notif = scheduler ?? LiveReplenishmentReminderNotificationScheduler.shared
        let effectiveAliases = aliases ?? ReceiptAIUserPreferenceStore.shared.allAliases()
        let cleanedName = itemName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanedName.isEmpty else {
            return .needsClarification(message: "请告诉我要提醒补货的具体商品名称。")
        }

        guard confirmed else {
            return .awaitingConfirmation(
                itemName: cleanedName,
                dueDate: dueDate,
                message: "尚未创建「\(cleanedName)」补货提醒。请先向用户确认商品和提醒时间，待用户明确确认后再创建。"
            )
        }

        guard let rawTargetDate = dueDate ?? reminderDate else {
            return .needsClarification(message: "请确认「\(cleanedName)」希望提醒的日期和时间。")
        }

        let targetResolved = applyingDefaultDaytimeIfNeeded(
            rawTargetDate,
            hasExplicitClockTime: hasExplicitClockTime,
            calendar: calendar
        )
        let targetDate = targetResolved.date
        let effectiveReminderDate: Date = {
            if let reminderDate {
                return applyingDefaultDaytimeIfNeeded(
                    reminderDate,
                    hasExplicitClockTime: hasExplicitClockTime,
                    calendar: calendar
                ).date
            }
            return targetDate
        }()

        // 拒绝用过去时间创建或改期补货提醒
        guard effectiveReminderDate > now else {
            return .pastDateRejected(
                itemName: cleanedName,
                requestedDate: effectiveReminderDate,
                message: "「\(cleanedName)」的提醒时间（\(formatDate(effectiveReminderDate))）已经过去了，没有创建提醒。请提供一个未来的日期和时间。"
            )
        }

        let itemKey = normalizedItemKey(for: cleanedName, aliases: effectiveAliases)
        let defaultMorningNote = targetResolved.defaultedToMorning ? "（未指定具体时刻，已默认设为上午 09:00）" : ""

        // 1. 同品查重与防静默改期
        if let existing = findActiveReminder(forItemKey: itemKey, in: repo) {
            let existingRecord = record(from: existing, itemKey: itemKey)
            let sameDay = existing.dueDate.map { calendar.isDate($0, inSameDayAs: targetDate) } ?? false
            if sameDay {
                return .alreadyExists(
                    existing: existingRecord,
                    message: "已存在「\(existing.title)」（\(formatDate(existing.dueDate ?? targetDate))），没有重复创建。"
                )
            }
            if !rescheduleConfirmed {
                let existingDateText = existing.dueDate.map(formatDate) ?? "未设日期"
                return .conflictNeedsRescheduleConfirmation(
                    existing: existingRecord,
                    requestedDate: targetDate,
                    message: "已有一条「\(existing.title)」（原定 \(existingDateText)）。为避免静默改期，请先向用户确认是否改到 \(formatDate(targetDate))\(defaultMorningNote)。"
                )
            }

            // 用户已明确确认改期：先校验权限，再调度新提醒，失败时保留原任务不动
            guard await ensureAuthorized(scheduler: notif) else {
                return .permissionDenied(
                    itemName: cleanedName,
                    message: "系统通知权限未开启，未改动原补货提醒。请在系统设置中开启通知权限后重试。"
                )
            }

            let oldDue = existing.dueDate
            let oldReminders = existing.remindersSet
            let oldAllDay = existing.isAllDay
            let newReminder = makeTaskReminder(targetDate: targetDate, reminderDate: effectiveReminderDate)

            existing.dueDate = targetDate
            existing.isAllDay = false
            existing.remindersSet = [newReminder]

            do {
                await notif.cancel(for: existing)
                try await notif.schedule(for: existing, reminders: [newReminder])
                existing.updatedAt = Date()
                if let ctx = existing.managedObjectContext {
                    try ctx.save()
                }
                repo.loadActiveTasks()
                let updated = record(from: existing, itemKey: itemKey)
                return .applied(
                    record: updated,
                    rescheduled: true,
                    summary: "已将「\(existing.title)」调整至 \(formatDate(targetDate))\(defaultMorningNote) 并更新系统提醒。"
                )
            } catch {
                existing.dueDate = oldDue
                existing.isAllDay = oldAllDay
                existing.remindersSet = oldReminders
                if !oldReminders.isEmpty {
                    try? await notif.schedule(for: existing, reminders: Array(oldReminders))
                }
                return .scheduleFailed(
                    itemName: cleanedName,
                    message: "更新「\(cleanedName)」补货提醒失败：\(error.localizedDescription)，原提醒保持不变。"
                )
            }
        }

        // 2. 新建前严格检查通知授权（未授权绝不建任务，绝不假成功）
        guard await ensureAuthorized(scheduler: notif) else {
            return .permissionDenied(
                itemName: cleanedName,
                message: "系统通知权限未开启，没有创建「\(cleanedName)」补货提醒。请在系统设置中允许通知后重试。"
            )
        }

        let marker = markerTag(for: itemKey)
        let userNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let descriptionText = (userNote?.isEmpty == false)
            ? "\(userNote!)\n\(marker)"
            : "根据近期购买记录确认的补货提醒。\n\(marker)"
        let title = cleanedName.hasPrefix("补货") ? cleanedName : "补货提醒：\(cleanedName)"
        let newReminder = makeTaskReminder(targetDate: targetDate, reminderDate: effectiveReminderDate)

        // 先以 reminders: nil 落库，避免 TodoRepository 后台 Task 抢先排提醒且吞错
        let task: TodoTask
        do {
            task = try repo.createTask(
                title: title,
                description: descriptionText,
                priority: .medium,
                dueDate: targetDate,
                isAllDay: false,
                reminders: nil
            )
        } catch {
            return .scheduleFailed(
                itemName: cleanedName,
                message: "创建「\(cleanedName)」补货任务失败：\(error.localizedDescription)"
            )
        }

        do {
            try await notif.schedule(for: task, reminders: [newReminder])
            task.remindersSet = [newReminder]
            task.updatedAt = Date()
            if let ctx = task.managedObjectContext {
                try ctx.save()
            }
            repo.loadActiveTasks()
            let created = record(from: task, itemKey: itemKey)
            return .applied(
                record: created,
                rescheduled: false,
                summary: "已创建「\(task.title)」，提醒时间：\(formatDate(effectiveReminderDate))\(defaultMorningNote)。"
            )
        } catch {
            // 排程失败立即回滚删除任务，严禁假成功或留下无通知的幽灵任务
            await notif.cancel(for: task)
            try? repo.deleteTask(task)
            repo.loadActiveTasks()
            return .scheduleFailed(
                itemName: cleanedName,
                message: "设置「\(cleanedName)」补货提醒失败：\(error.localizedDescription)。未保留提醒任务。"
            )
        }
    }

    // MARK: - 买过新货联动检测 & 完成/顺延闭环

    static func detectFulfilledReminders(
        forPurchasedItems itemNames: [String],
        purchasedAt: Date,
        todoRepo: TodoRepository? = nil,
        aliases: [String: String]? = nil
    ) -> [FulfilledReplenishmentMatch] {
        guard !itemNames.isEmpty else { return [] }
        let repo = todoRepo ?? .shared
        let effectiveAliases = aliases ?? ReceiptAIUserPreferenceStore.shared.allAliases()
        repo.loadActiveTasks()

        var seenReminderIDs = Set<UUID>()
        var matches: [FulfilledReplenishmentMatch] = []

        for rawName in itemNames {
            let key = normalizedItemKey(for: rawName, aliases: effectiveAliases)
            guard !key.isEmpty else { continue }
            let tag = markerTag(for: key)
            guard let existing = repo.activeTasks.first(where: {
                !$0.deletedFlag && !$0.completed && !$0.archived && ($0.desc?.contains(tag) == true)
            }), seenReminderIDs.insert(existing.id).inserted else { continue }

            let rec = record(from: existing, itemKey: key)
            let dueText = existing.dueDate.map(formatDate) ?? "待定时间"
            matches.append(FulfilledReplenishmentMatch(
                existingReminder: rec,
                purchasedItemName: rawName,
                purchasedAt: purchasedAt,
                promptMessage: "检测到你近期已买过「\(rawName)」，但仍有一条未完成的「\(existing.title)」（原定 \(dueText)）。要标记完成还是顺延到下次？"
            ))
        }
        return matches
    }

    static func completeOrRolloverReminder(
        itemName: String,
        nextDueDate: Date? = nil,
        hasExplicitClockTime: Bool = false,
        confirmed: Bool,
        aliases: [String: String]? = nil,
        now: Date = Date(),
        todoRepo: TodoRepository? = nil,
        scheduler: (any ReplenishmentReminderNotificationScheduling)? = nil,
        calendar: Calendar = .current
    ) async -> ReplenishmentReminderOutcome {
        let repo = todoRepo ?? .shared
        let notif = scheduler ?? LiveReplenishmentReminderNotificationScheduler.shared
        let effectiveAliases = aliases ?? ReceiptAIUserPreferenceStore.shared.allAliases()
        let cleanedName = itemName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanedName.isEmpty else {
            return .needsClarification(message: "请告诉我要关闭或顺延哪个商品的补货提醒。")
        }
        guard confirmed else {
            return .awaitingConfirmation(
                itemName: cleanedName,
                dueDate: nextDueDate,
                message: "尚未关闭「\(cleanedName)」的旧补货提醒，请先向用户确认是否标记完成或顺延。"
            )
        }
        let itemKey = normalizedItemKey(for: cleanedName, aliases: effectiveAliases)
        guard let existing = findActiveReminder(forItemKey: itemKey, in: repo) else {
            return .notFound(itemName: cleanedName, message: "未找到「\(cleanedName)」的活跃补货提醒。")
        }

        let oldRecord = record(from: existing, itemKey: itemKey)
        await notif.cancel(for: existing)
        do {
            try repo.completeTask(existing)
        } catch {
            return .scheduleFailed(itemName: cleanedName, message: "关闭「\(cleanedName)」补货提醒失败：\(error.localizedDescription)")
        }

        guard let nextDueDate else {
            return .completed(
                record: oldRecord,
                nextRecord: nil,
                message: "已将「\(oldRecord.title)」标记完成，并移除旧提醒。"
            )
        }

        let nextOutcome = await createOrCheckReminder(
            itemName: cleanedName,
            dueDate: nextDueDate,
            confirmed: true,
            rescheduleConfirmed: true,
            hasExplicitClockTime: hasExplicitClockTime,
            aliases: effectiveAliases,
            now: now,
            todoRepo: repo,
            scheduler: notif,
            calendar: calendar
        )
        switch nextOutcome {
        case .applied(let nextRecord, _, let summary):
            return .completed(
                record: oldRecord,
                nextRecord: nextRecord,
                message: "已完成旧提醒，并顺延创建新周期：\(summary)"
            )
        default:
            return .completed(
                record: oldRecord,
                nextRecord: nil,
                message: "已将旧提醒标记完成；但新周期提醒未创建成功（请重新确认日期或通知权限）。"
            )
        }
    }

    static func cancelReminder(
        itemName: String,
        aliases: [String: String]? = nil,
        todoRepo: TodoRepository? = nil,
        scheduler: (any ReplenishmentReminderNotificationScheduling)? = nil
    ) async -> ReplenishmentReminderOutcome {
        let repo = todoRepo ?? .shared
        let notif = scheduler ?? LiveReplenishmentReminderNotificationScheduler.shared
        let effectiveAliases = aliases ?? ReceiptAIUserPreferenceStore.shared.allAliases()
        let cleanedName = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedName.isEmpty else {
            return .needsClarification(message: "请告诉我要取消哪个商品的补货提醒。")
        }
        let itemKey = normalizedItemKey(for: cleanedName, aliases: effectiveAliases)
        guard let existing = findActiveReminder(forItemKey: itemKey, in: repo) else {
            return .notFound(itemName: cleanedName, message: "未找到「\(cleanedName)」的活跃补货提醒。")
        }
        let snapshot = record(from: existing, itemKey: itemKey)
        await notif.cancel(for: existing)
        do {
            try repo.deleteTask(existing)
            return .cancelled(
                record: snapshot,
                message: "已取消「\(snapshot.title)」，并移除对应系统提醒。"
            )
        } catch {
            return .scheduleFailed(
                itemName: cleanedName,
                message: "取消「\(cleanedName)」补货提醒失败：\(error.localizedDescription)"
            )
        }
    }

    // MARK: - 多设备 iCloud 同步后自动重排与清理本设备本地通知

    static func syncLocalNotificationsForAllReminders(
        todoRepo: TodoRepository? = nil,
        scheduler: (any ReplenishmentReminderNotificationScheduling)? = nil,
        now: Date = Date()
    ) async -> ReplenishmentSyncSummary {
        let repo = todoRepo ?? .shared
        let notif = scheduler ?? LiveReplenishmentReminderNotificationScheduler.shared
        let auth = await notif.authorizationState()

        let req = TodoTask.fetchRequest()
        req.predicate = NSPredicate(format: "desc CONTAINS %@", markerPrefix)
        let allReplenishmentTasks = (try? repo.context.fetch(req)) ?? []

        var scheduledCount = 0
        var cancelledCount = 0

        for task in allReplenishmentTasks {
            if task.deletedFlag || task.completed || task.archived {
                await notif.cancel(for: task)
                cancelledCount += 1
                continue
            }
            guard auth == .authorized else { continue }
            guard let due = task.dueDate, due > now else {
                await notif.cancel(for: task)
                cancelledCount += 1
                continue
            }
            let reminders = task.remindersArray.isEmpty ? [TaskReminder(offsetMinutes: 0)] : task.remindersArray
            await notif.cancel(for: task)
            if (try? await notif.schedule(for: task, reminders: reminders)) != nil {
                scheduledCount += 1
            }
        }

        return ReplenishmentSyncSummary(
            scheduledCount: scheduledCount,
            cancelledCount: cancelledCount,
            skippedUnauthorized: auth != .authorized
        )
    }

    // MARK: - 辅助

    private static func ensureAuthorized(scheduler: any ReplenishmentReminderNotificationScheduling) async -> Bool {
        switch await scheduler.authorizationState() {
        case .authorized:
            return true
        case .denied:
            return false
        case .notDetermined:
            return await scheduler.requestAuthorization()
        }
    }

    private static func makeTaskReminder(targetDate: Date, reminderDate: Date) -> TaskReminder {
        if abs(reminderDate.timeIntervalSince(targetDate)) < 60 {
            return TaskReminder(offsetMinutes: 0)
        }
        return TaskReminder(triggerDate: reminderDate)
    }

    private static func record(from task: TodoTask, itemKey: String) -> ReplenishmentReminderRecord {
        let reminderDate = task.remindersArray.first?.triggerDate ?? task.dueDate
        return ReplenishmentReminderRecord(
            taskId: task.id,
            title: task.title,
            itemKey: itemKey,
            dueDate: task.dueDate,
            reminderDate: reminderDate
        )
    }

    private static func formatDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
}

/// 监听 iCloud 远端变更后自动重排/清理本设备补货提醒本地通知（防抖 2 秒，iOS + Mac 共享）
@MainActor
final class ReceiptReplenishmentReminderSyncObserver {
    static let shared = ReceiptReplenishmentReminderSyncObserver()

    private var observer: NSObjectProtocol?
    private var debounceTask: Task<Void, Never>?

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .NSPersistentStoreRemoteChange,
            object: CoreDataStack.shared.persistentContainer.persistentStoreCoordinator,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleSync()
            }
        }
    }

    func scheduleSync() {
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            _ = await ReceiptReplenishmentReminderService.syncLocalNotificationsForAllReminders()
        }
    }
}
