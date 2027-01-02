//
//  ChatAgentLocalWriteAdapter+Finance.swift
//  Holo
//
//  manage_finance 全模块写操作执行器：
//  - 支出/收入（含标签、项目、分期）、转账（含手续费）、退款冲抵、修改与二次确认删除账单
//  - 周/月/年预算设置与删除、账户余额对账校准
//  - 订阅/分期/大件持有及使用打卡、专项财务项目、账户管理（含信用卡账单日还款日）、分类管理
//

import Foundation
import CoreData

extension ChatAgentLocalWriteAdapter {

    @MainActor
    /// P1-4 写操作意图级幂等缓存（按显式 idempotency_key / client_intent_id 去重，防保存后丢回执/重试重复落库；不同意图同额操作各自独立成功）
    private static var writeIdempotencyCache: [String: ChatAgentToolExecutionOutput] = [:]

    static func resetWriteIdempotencyCacheForTesting() {
        writeIdempotencyCache.removeAll()
    }

    static func handleManageFinance(args: [String: Any], originalInput: String? = nil) async -> ChatAgentToolExecutionOutput {
        let action = ((args["action"] as? String) ?? "").lowercased()
        let rawIntentKey = (args["idempotency_key"] as? String)
            ?? (args["client_intent_id"] as? String)
            ?? (args["intent_id"] as? String)
        let normalizedIntentKey = rawIntentKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let key = normalizedIntentKey, !key.isEmpty,
           let cached = await MainActor.run(body: { writeIdempotencyCache[key] }) {
            return cached
        }
        FinanceRepository.shared.setup()

        let output: ChatAgentToolExecutionOutput
        switch action {
        case "record_expense", "record_income":
            output = await handleRecordExpenseOrIncome(action: action, args: args, originalInput: originalInput)
        case "record_transfer":
            output = handleRecordTransfer(args: args)
        case "record_refund":
            output = await handleRecordRefund(args: args)
        case "update_transaction":
            output = await handleUpdateTransaction(args: args)
        case "delete_transaction":
            output = await handleDeleteTransaction(args: args)
        case "set_budget":
            let fields = buildManageFinanceFields(action: action, args: args)
            output = await routeThroughIntentRouter(intent: .setBudget, fields: fields, action: action, originalInput: originalInput)
        case "delete_budget":
            output = handleDeleteBudget(args: args)
        case "reconcile_account":
            output = handleReconcileAccount(args: args)
        case "manage_spending_project":
            output = handleManageSpendingProject(args: args)
        case "manage_finance_project":
            output = handleManageFinanceProject(args: args)
        case "manage_account":
            output = handleManageAccount(args: args)
        case "manage_category":
            output = await handleManageCategory(args: args)
        case "manage_receipt_ai_preferences":
            output = handleManageReceiptAIPreferences(args: args)
        default:
            return errorOutput(action: action, message: "不支持的财务操作类型：\(action)")
        }
        if let key = normalizedIntentKey, !key.isEmpty,
           (output.writtenAction != nil || output.actionReceipt != nil) {
            await MainActor.run {
                writeIdempotencyCache[key] = output
            }
        }
        return output
    }

    /// 购物小账 AI 偏好管理：保存/移除用户确认商品别名，以及单张敏感小票「不参与 AI 分析」开关
    @MainActor
    static func handleManageReceiptAIPreferences(
        args: [String: Any],
        store: ReceiptAIUserPreferenceStore? = nil
    ) -> ChatAgentToolExecutionOutput {
        let prefStore = store ?? ReceiptAIUserPreferenceStore.shared
        let sub = ((args["sub_action"] as? String) ?? "").lowercased()
        switch sub {
        case "save_alias":
            let src = ((args["alias_source"] as? String) ?? (args["name"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let target = ((args["alias_target"] as? String) ?? (args["new_name"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !src.isEmpty, !target.isEmpty else {
                return needsClarification(action: "manage_receipt_ai_preferences", message: "请说明要归并的原商品名和标准商品名。")
            }
            guard prefStore.saveAlias(from: src, to: target, source: .chatAI) else {
                return errorOutput(action: "manage_receipt_ai_preferences", message: "这两个商品名相同或无效，无需保存别名。")
            }
            return applied(
                action: "manage_receipt_ai_preferences",
                summary: "已记住「\(src)」和「\(target)」是同一款商品，后续对比和统计会自动合并。",
                extra: [
                    "sub_action": sub,
                    "alias_source": src,
                    "alias_target": target,
                ]
            )
        case "remove_alias":
            let src = ((args["alias_source"] as? String) ?? (args["name"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !src.isEmpty else {
                return needsClarification(action: "manage_receipt_ai_preferences", message: "请说明要取消归并的商品别名。")
            }
            guard prefStore.removeAlias(for: src) else {
                return notFound(action: "manage_receipt_ai_preferences", message: "未找到「\(src)」的已保存商品别名。")
            }
            return applied(
                action: "manage_receipt_ai_preferences",
                summary: "已移除「\(src)」的商品别名归并。",
                extra: ["sub_action": sub, "alias_source": src]
            )
        case "exclude_receipt", "include_receipt":
            let exclude = (sub == "exclude_receipt")
            let rawId = ((args["transaction_id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let txId = UUID(uuidString: rawId) else {
                return needsClarification(action: "manage_receipt_ai_preferences", message: "请提供要调整隐私设置的小票账单编号。")
            }
            prefStore.setExcluded(exclude, for: txId)
            return applied(
                action: "manage_receipt_ai_preferences",
                summary: exclude
                    ? "已将该小票明细设为不参与 AI 分析（主账单金额仍正常计入总支出）。"
                    : "已恢复该小票明细参与 AI 分析。",
                extra: [
                    "sub_action": sub,
                    "transaction_id": txId.uuidString,
                    "excluded": exclude,
                ]
            )
        default:
            return errorOutput(action: "manage_receipt_ai_preferences", message: "不支持的购物小账 AI 偏好子动作：\(sub)")
        }
    }

    // MARK: - 记支出 / 记收入（复用 IntentRouter 并补充标签）

    @MainActor
    private static func handleRecordExpenseOrIncome(action: String, args: [String: Any], originalInput: String? = nil) async -> ChatAgentToolExecutionOutput {
        let intent: AIIntent = (action == "record_income") ? .recordIncome : .recordExpense
        let fields = buildManageFinanceFields(action: action, args: args)
        let output = await routeThroughIntentRouter(intent: intent, fields: fields, action: action, originalInput: originalInput)

        let tags = parseStringArray(args["tags"])
        if !tags.isEmpty,
           let txIdStr = output.writtenAction?.linkedEntityId,
           let txId = UUID(uuidString: txIdStr),
           let tx = FinanceRepository.shared.findTransaction(by: txId) {
            try? await FinanceRepository.shared.updateTransaction(tx, updates: TransactionUpdates(tags: tags))
        }
        return output
    }

    // MARK: - 账户间转账（直接创建双腿转账流水，支持可选手续费）

    @MainActor
    private static func handleRecordTransfer(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        guard let amount = parseDecimal(args["amount"]), amount > 0 else {
            return needsClarification(action: "record_transfer", message: "请告诉我要转账的金额。")
        }
        let fromName = ((args["account"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let toName = ((args["to_account"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fromName.isEmpty, !toName.isEmpty else {
            return needsClarification(action: "record_transfer", message: "请说明转出账户和转入账户名称。")
        }
        guard let fromAccount = matchFinanceAccount(named: fromName) else {
            return notFound(action: "record_transfer", message: "未找到转出账户「\(fromName)」。")
        }
        guard let toAccount = matchFinanceAccount(named: toName) else {
            return notFound(action: "record_transfer", message: "未找到转入账户「\(toName)」。")
        }
        guard fromAccount.id != toAccount.id else {
            return errorOutput(action: "record_transfer", message: "转出账户和转入账户不能是同一个账户。")
        }

        let fee = parseDecimal(args["transfer_fee"]) ?? 0
        let date = (args["date"] as? String).flatMap { parseDateTimeString($0) } ?? Date()
        let note = (args["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            _ = try FinanceRepository.shared.createTransfer(
                from: fromAccount,
                to: toAccount,
                amount: amount,
                fee: max(0, fee),
                date: date,
                note: note
            )
            let feeText = fee > 0 ? "（手续费 ¥\(fee)）" : ""
            let receipt = ChatAgentActionReceiptPayload(
                kicker: fee > 0 ? "账户转账 · 手续费 ¥\(fee)" : "账户转账",
                title: "\(fromAccount.name) → \(toAccount.name)",
                valueText: "¥\(amount)",
                valueStyle: .normal,
                targetDomain: .finance,
                entityId: nil
            )
            return applied(
                action: "record_transfer",
                summary: "已记录转账：从「\(fromAccount.name)」转入「\(toAccount.name)」¥\(amount)\(feeText)",
                actionReceipt: receipt
            )
        } catch {
            return errorOutput(action: "record_transfer", message: error.localizedDescription)
        }
    }

    // MARK: - 记退款（关联原支出冲减分类统计）

    @MainActor
    private static func handleRecordRefund(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        guard let amount = parseDecimal(args["amount"]), amount > 0 else {
            return needsClarification(action: "record_refund", message: "请告诉我要记录的退款金额。")
        }
        let kw = ((args["target_keyword"] as? String) ?? (args["note"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = await findRecentTransactions(keyword: kw, targetDate: args["target_date"] as? String, expenseOnly: true)
            .filter { !$0.isInstallment }

        if matched.isEmpty {
            return notFound(action: "record_refund", message: "近 90 天内未找到匹配「\(kw)」的原支出账单，无法关联退款。")
        }
        if matched.count > 1 {
            let samples = matched.prefix(5).map { formatTxSummary($0) }
            return needsClarification(
                action: "record_refund",
                message: "找到多笔相关支出：\(samples.joined(separator: "、"))，请确认要退款的是哪一笔。",
                matchedTitles: samples
            )
        }

        let original = matched[0]
        let date = (args["date"] as? String).flatMap { parseDateTimeString($0) } ?? Date()
        let account = (args["account"] as? String).flatMap { matchFinanceAccount(named: $0) } ?? original.account
        let remark = (args["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            let refund = try await FinanceRepository.shared.addRefundTransaction(
                original: original,
                amount: amount,
                date: date,
                account: account,
                remark: remark
            )
            let origTitle = (original.note?.isEmpty == false) ? original.note! : (original.category?.name ?? "原支出")
            let receipt = ChatAgentActionReceiptPayload(
                kicker: "退款冲抵 · 关联「\(origTitle)」",
                title: "\(original.category?.name ?? "消费")支出冲减",
                valueText: "-¥\(amount)",
                valueStyle: .success,
                targetDomain: .finance,
                entityId: refund.id.uuidString
            )
            return applied(
                action: "record_refund",
                summary: "已记录退款 ¥\(amount)，并关联冲减「\(origTitle)」所在分类支出",
                extra: ["transaction_id": refund.id.uuidString],
                actionReceipt: receipt
            )
        } catch {
            return errorOutput(action: "record_refund", message: error.localizedDescription)
        }
    }

    // MARK: - 修改已有账单

    @MainActor
    private static func handleUpdateTransaction(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["note"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = await findRecentTransactions(keyword: kw, targetDate: args["target_date"] as? String, expenseOnly: false)

        if matched.isEmpty {
            let targetDesc = kw.isEmpty ? "指定账单" : "「\(kw)」"
            return notFound(action: "update_transaction", message: "近 90 天内未找到匹配\(targetDesc)的账单记录。", riskTier: "yellow")
        }
        if matched.count > 1 {
            let samples = matched.prefix(5).map { formatTxSummary($0) }
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "yellow",
                    "action": "update_transaction",
                    "matched_count": matched.count,
                    "matched_samples": samples,
                    "card_rendered": false,
                    "message": "找到 \(matched.count) 笔相关账单：\(samples.joined(separator: "、"))，请用户说明要修改哪一笔（可带上日期或金额）。",
                ])
            )
        }

        let tx = matched[0]
        var updates = TransactionUpdates()
        var changedParts: [String] = []

        if let newAmt = parseDecimal(args["amount"]), newAmt > 0 {
            updates.amount = newAmt
            changedParts.append("金额改为 ¥\(newAmt)")
        }
        if let newNote = (args["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !newNote.isEmpty,
           newNote != kw {
            updates.note = newNote
            changedParts.append("备注改为「\(newNote)」")
        }
        if let newDateRaw = args["date"] as? String,
           let newDate = parseDateTimeString(newDateRaw) {
            updates.date = newDate
            changedParts.append("日期已更新")
        }
        if let accName = (args["account"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !accName.isEmpty,
           let acc = matchFinanceAccount(named: accName) {
            updates.account = acc
            changedParts.append("账户改为「\(acc.name)」")
        }
        if let catName = (args["category"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !catName.isEmpty,
           let cat = matchFinanceCategory(named: catName, type: tx.transactionType) {
            updates.category = cat
            changedParts.append("分类改为「\(cat.name)」")
        }
        let tags = parseStringArray(args["tags"])
        if !tags.isEmpty {
            updates.tags = tags
            changedParts.append("标签设为 \(tags.joined(separator: "、"))")
        }
        if let projName = (args["project"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !projName.isEmpty {
            let (matchedProj, _) = FinanceProjectRepository.matchProjectCandidate(projName, in: FinanceProjectRepository.shared.activeProjects())
            if let matchedProj {
                updates.financeProjectId = .some(matchedProj.id)
                changedParts.append("挂靠项目「\(matchedProj.name)」")
            }
        }

        guard !changedParts.isEmpty else {
            return needsClarification(action: "update_transaction", message: "请告诉我要把「\(formatTxSummary(tx))」的哪些内容改成什么。")
        }

        do {
            try await FinanceRepository.shared.updateTransaction(tx, updates: updates)
            return applied(
                action: "update_transaction",
                summary: "已更新账单「\(formatTxSummary(tx))」：\(changedParts.joined(separator: "，"))"
            )
        } catch {
            return errorOutput(action: "update_transaction", message: error.localizedDescription)
        }
    }

    // MARK: - 删除已有账单（红灯两步确认：首次必拦，用户二次确认 confirmed=true 才软删入回收站）

    @MainActor
    private static func handleDeleteTransaction(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["note"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = await findRecentTransactions(keyword: kw, targetDate: args["target_date"] as? String, expenseOnly: false)

        if matched.isEmpty {
            let targetDesc = kw.isEmpty ? "指定账单" : "「\(kw)」"
            return notFound(action: "delete_transaction", message: "近 90 天内未找到匹配\(targetDesc)的账单记录。", riskTier: "red")
        }

        let confirmed = (args["confirmed"] as? Bool) ?? false
        let sampleSummaries = matched.prefix(5).map { formatTxSummary($0) }

        if !confirmed || matched.count > 1 {
            let dangerCard: ChatAgentDangerConfirmPayload?
            if matched.count == 1 {
                let tx = matched[0]
                let label = (tx.note?.isEmpty == false) ? tx.note! : (tx.category?.name ?? "账单")
                let accPart = tx.account?.name ?? ""
                dangerCard = ChatAgentDangerConfirmPayload(
                    actionKind: .deleteTransaction,
                    kicker: "删除确认 · 账单",
                    itemTitle: accPart.isEmpty ? label : "\(label) · \(accPart)",
                    itemValue: "¥\(String(format: "%.2f", tx.amount.doubleValue))",
                    consequenceNote: "删除后 30 天内可在「设置 → 回收站」恢复。",
                    entityId: tx.id.uuidString
                )
            } else {
                dangerCard = nil
            }
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "red",
                    "action": "delete_transaction",
                    "matched_count": matched.count,
                    "matched_samples": sampleSummaries,
                    "card_rendered": dangerCard != nil,
                    "message": matched.count == 1
                        ? "已查到账单「\(sampleSummaries[0])」并在下方展示删除确认卡，请简短引导用户在卡片上确认或取消，切勿声称已删除。"
                        : "已查到 \(matched.count) 笔相关账单（\(sampleSummaries.joined(separator: "、"))）。请让用户明确要删除哪一笔并确认，切勿声称已删除。",
                ]),
                dangerConfirm: dangerCard
            )
        }

        let target = matched[0]
        let summary = formatTxSummary(target)
        do {
            try await FinanceRepository.shared.deleteTransaction(target)
            return applied(
                action: "delete_transaction",
                summary: "已删除账单「\(summary)」（30 天内可在回收站恢复）"
            )
        } catch {
            return errorOutput(action: "delete_transaction", message: error.localizedDescription)
        }
    }

    // MARK: - 删除预算

    @MainActor
    private static func handleDeleteBudget(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        guard let account = FinanceRepository.shared.getDefaultAccountSync() else {
            return notFound(action: "delete_budget", message: "未找到默认账户。")
        }
        let period: BudgetPeriod = {
            switch ((args["budget_period"] as? String) ?? "monthly").lowercased() {
            case "week", "weekly": return .week
            case "year", "yearly": return .year
            default: return .month
            }
        }()
        let repo = BudgetRepository.shared
        let catName = (args["category"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let targetBudget: Budget?
        if let catName, !catName.isEmpty {
            guard let cat = matchFinanceCategory(named: catName, type: .expense) else {
                return notFound(action: "delete_budget", message: "未找到支出分类「\(catName)」，未删除任何预算。")
            }
            targetBudget = repo.getCategoryBudget(forAccount: account.id, categoryId: cat.id, period: period)
        } else {
            targetBudget = repo.getTotalBudget(forAccount: account.id, period: period)
        }
        guard let budget = targetBudget else {
            return notFound(action: "delete_budget", message: "未找到对应的\(period.displayName)预算。")
        }
        do {
            try repo.deleteBudget(budget)
            let label = (catName?.isEmpty == false) ? "「\(catName!)」" : "总"
            return applied(action: "delete_budget", summary: "已删除\(period.displayName)\(label)预算")
        } catch {
            return errorOutput(action: "delete_budget", message: error.localizedDescription)
        }
    }

    // MARK: - 账户余额对账校准

    @MainActor
    private static func handleReconcileAccount(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let accName = ((args["account"] as? String) ?? (args["target_keyword"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accName.isEmpty else {
            return needsClarification(action: "reconcile_account", message: "请告诉我要对账校准哪个账户。")
        }
        guard let newBalance = parseDecimal(args["amount"]) else {
            return needsClarification(action: "reconcile_account", message: "请告诉我「\(accName)」当前的实际余额。")
        }
        guard let account = matchFinanceAccount(named: accName) else {
            return notFound(action: "reconcile_account", message: "未找到账户「\(accName)」。")
        }
        let note = (args["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try FinanceRepository.shared.adjustBalance(account: account, newBalance: newBalance, note: note ?? "对话余额对账校准")
            FinanceRepository.shared.markReconciled(account, balance: newBalance)
            let receipt = ChatAgentActionReceiptPayload(
                kicker: "余额对账校准",
                title: account.name,
                valueText: "¥\(newBalance)",
                valueStyle: .normal,
                targetDomain: .finance,
                entityId: account.id.uuidString
            )
            return applied(
                action: "reconcile_account",
                summary: "已将「\(account.name)」余额校准为 ¥\(newBalance)（已自动生成平账差额，不计入日常收支）",
                actionReceipt: receipt
            )
        } catch {
            return errorOutput(action: "reconcile_account", message: error.localizedDescription)
        }
    }

    // MARK: - 订阅 / 分期 / 大件持有与使用打卡（SpendingProject）

    @MainActor
    private static func handleManageSpendingProject(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let sub = ((args["sub_action"] as? String) ?? "create").lowercased()
        let name = ((args["name"] as? String) ?? (args["target_keyword"] as? String) ?? (args["project"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let repo = SpendingProjectRepository.shared

        if sub == "create" {
            guard !name.isEmpty else {
                return needsClarification(action: "manage_spending_project", message: "请告诉我要创建的订阅或大件名称。")
            }
            guard let amount = parseDecimal(args["amount"]), amount > 0 else {
                return needsClarification(action: "manage_spending_project", message: "请告诉我「\(name)」的金额。")
            }
            let mode = ((args["spending_mode"] as? String) ?? "subscription").lowercased()
            let kind: SpendingProjectKind = (mode == "one_off") ? .oneOff : .recurring
            let freq: SpendingProjectFrequency? = {
                guard kind == .recurring else { return nil }
                switch ((args["frequency"] as? String) ?? "monthly").lowercased() {
                case "weekly": return .weekly
                case "quarterly": return .quarterly
                case "yearly": return .yearly
                default: return .monthly
                }
            }()
            let startDate = (args["date"] as? String).flatMap { parseDateTimeString($0) } ?? Date()
            let maxOcc = Int32(parseInt(args["installment_periods"]) ?? 0)
            let lifespan = Int32(parseInt(args["lifespan_days"]) ?? 0)
            let autoGen = (args["auto_generate"] as? Bool) ?? (kind == .recurring)
            let leadDays = parseInt(args["reminder_lead_days"])
            let category = (args["category"] as? String).flatMap { matchFinanceCategory(named: $0, type: .expense) }
            let account = (args["account"] as? String).flatMap { matchFinanceAccount(named: $0) }
                ?? FinanceRepository.shared.getDefaultAccountSync()
            do {
                let created = try repo.create(
                    name: name,
                    kind: kind,
                    amount: amount,
                    frequency: freq,
                    startDate: startDate,
                    maxOccurrences: maxOcc,
                    plannedLifespanDays: lifespan,
                    category: category,
                    account: account,
                    autoGenerateTransaction: autoGen,
                    reminderEnabled: leadDays != nil,
                    reminderLeadDays: Int32(leadDays ?? 3)
                )
                let label = (kind == .oneOff) ? "大件持有" : (maxOcc > 0 ? "分期项目" : "固定订阅")
                return applied(action: "manage_spending_project", summary: "已创建\(label)「\(created.name)」¥\(amount)")
            } catch {
                return errorOutput(action: "manage_spending_project", message: error.localizedDescription)
            }
        }

        guard !name.isEmpty else {
            return needsClarification(action: "manage_spending_project", message: "请告诉我要操作的订阅或大件名称。")
        }
        let all = repo.allProjects()
        let lower = name.lowercased()
        guard let target = all.first(where: { $0.name.lowercased() == lower })
                ?? all.first(where: { $0.name.lowercased().contains(lower) }) else {
            return notFound(action: "manage_spending_project", message: "未找到订阅或大件「\(name)」。")
        }

        do {
            switch sub {
            case "pause":
                try repo.updatePause(for: target, isPaused: true)
                return applied(action: "manage_spending_project", summary: "已暂停订阅「\(target.name)」")
            case "resume":
                try repo.updatePause(for: target, isPaused: false)
                return applied(action: "manage_spending_project", summary: "已恢复订阅「\(target.name)」")
            case "record_usage":
                let date = (args["date"] as? String).flatMap { parseDateTimeString($0) } ?? Date()
                try repo.recordUsage(for: target, date: date)
                let receipt = ChatAgentActionReceiptPayload(
                    kicker: "大件使用打卡",
                    title: target.name,
                    valueText: "已打卡",
                    valueStyle: .muted,
                    targetDomain: .finance
                )
                return applied(action: "manage_spending_project", summary: "已为「\(target.name)」记录一次使用打卡", actionReceipt: receipt)
            case "delete":
                let confirmed = (args["confirmed"] as? Bool) ?? false
                if !confirmed {
                    let danger = ChatAgentDangerConfirmPayload(
                        actionKind: .deleteSpendingProject,
                        kicker: "删除确认 · 订阅与大件",
                        itemTitle: target.name,
                        consequenceNote: "删除后将停止后续自动记账与成本摊销统计。",
                        entityId: target.objectID.uriRepresentation().absoluteString
                    )
                    return ChatAgentToolExecutionOutput(
                        modelResultJSON: encodeJSON([
                            "status": "awaiting_user_confirmation",
                            "risk_tier": "red",
                            "action": "manage_spending_project",
                            "card_rendered": true,
                            "message": "已在下方展示删除确认卡，请简短引导用户在卡片上确认或取消。",
                        ]),
                        dangerConfirm: danger
                    )
                }
                try repo.deleteProject(id: target.objectID)
                return applied(action: "manage_spending_project", summary: "已删除「\(target.name)」")
            default:
                return errorOutput(action: "manage_spending_project", message: "不支持的子动作：\(sub)")
            }
        } catch {
            return errorOutput(action: "manage_spending_project", message: error.localizedDescription)
        }
    }

    // MARK: - 专项财务项目（FinanceProject）

    @MainActor
    private static func handleManageFinanceProject(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let sub = ((args["sub_action"] as? String) ?? "create").lowercased()
        let name = ((args["project"] as? String) ?? (args["name"] as? String) ?? (args["target_keyword"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return needsClarification(action: "manage_finance_project", message: "请告诉我要操作的财务项目名称。")
        }
        let repo = FinanceProjectRepository.shared
        do {
            if sub == "create" {
                let budget = parseDecimal(args["amount"])
                let note = (args["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let startDate = (args["date"] as? String).flatMap { parseDateTimeString($0) }
                let created = try repo.create(
                    name: name,
                    icon: "folder",
                    color: "#3B82F6",
                    note: note,
                    startDate: startDate,
                    budgetAmount: budget
                )
                let budgetText = budget.map { "，预算 ¥\($0)" } ?? ""
                return applied(action: "manage_finance_project", summary: "已创建财务项目「\(created.name)」\(budgetText)")
            }

            let lower = name.lowercased()
            let all = repo.allProjects()
            guard let target = all.first(where: { $0.name.lowercased() == lower })
                    ?? all.first(where: { $0.name.lowercased().contains(lower) }) else {
                return notFound(action: "manage_finance_project", message: "未找到财务项目「\(name)」。")
            }

            switch sub {
            case "complete":
                try repo.updateStatus(target, status: .completed)
                return applied(action: "manage_finance_project", summary: "已将财务项目「\(target.name)」标记为已完成")
            case "archive":
                try repo.updateStatus(target, status: .archived)
                return applied(action: "manage_finance_project", summary: "已归档财务项目「\(target.name)」")
            case "delete":
                let confirmed = (args["confirmed"] as? Bool) ?? false
                if !confirmed {
                    let danger = ChatAgentDangerConfirmPayload(
                        actionKind: .deleteFinanceProject,
                        kicker: "删除确认 · 财务项目",
                        itemTitle: target.name,
                        consequenceNote: "删除项目不会删除已挂靠的账单，仅解除项目汇总视图。",
                        entityId: target.id.uuidString
                    )
                    return ChatAgentToolExecutionOutput(
                        modelResultJSON: encodeJSON([
                            "status": "awaiting_user_confirmation",
                            "risk_tier": "red",
                            "action": "manage_finance_project",
                            "card_rendered": true,
                            "message": "已在下方展示删除确认卡，请简短引导用户在卡片上确认或取消。",
                        ]),
                        dangerConfirm: danger
                    )
                }
                try repo.deleteProject(target)
                return applied(action: "manage_finance_project", summary: "已删除财务项目「\(target.name)」")
            default:
                return errorOutput(action: "manage_finance_project", message: "不支持的财务项目子动作：\(sub)")
            }
        } catch {
            return errorOutput(action: "manage_finance_project", message: error.localizedDescription)
        }
    }

    // MARK: - 账户管理（新建/归档/恢复/设默认/信用卡账单日与还款日）

    @MainActor
    private static func handleManageAccount(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let sub = ((args["sub_action"] as? String) ?? "create").lowercased()
        let name = ((args["account"] as? String) ?? (args["name"] as? String) ?? (args["target_keyword"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return needsClarification(action: "manage_account", message: "请告诉我要操作的账户名称。")
        }
        let repo = FinanceRepository.shared
        do {
            if sub == "create" {
                let accType: AccountType = {
                    switch ((args["account_type"] as? String) ?? "digital_wallet").lowercased() {
                    case "cash": return .cash
                    case "savings": return .bank
                    case "debit": return .card
                    case "credit": return .creditCard
                    case "other": return .other
                    default: return .digital
                    }
                }()
                let initial = parseDecimal(args["amount"]) ?? 0
                let limit = parseDecimal(args["credit_limit"])
                let billingDay = parseInt(args["billing_day"])
                let dueDay = parseInt(args["due_day"])
                let leadDays = parseInt(args["reminder_lead_days"])
                let created = try repo.addAccount(
                    name: name,
                    type: accType,
                    initialBalance: initial,
                    notes: args["note"] as? String,
                    billingDay: billingDay,
                    dueDay: dueDay,
                    creditLimit: limit,
                    dueReminderEnabled: leadDays != nil ? true : nil,
                    dueReminderLeadDays: leadDays
                )
                return applied(action: "manage_account", summary: "已创建\(accType.displayName)账户「\(created.name)」")
            }

            let includeArchived = (sub == "unarchive")
            guard let target = matchFinanceAccount(named: name, includeArchived: includeArchived) else {
                return notFound(action: "manage_account", message: "未找到账户「\(name)」。")
            }
            switch sub {
            case "archive":
                try repo.archiveAccount(target)
                return applied(action: "manage_account", summary: "已归档账户「\(target.name)」")
            case "unarchive":
                repo.unarchiveAccount(target)
                return applied(action: "manage_account", summary: "已恢复账户「\(target.name)」")
            case "set_default":
                repo.setDefaultAccount(target)
                return applied(action: "manage_account", summary: "已将「\(target.name)」设为默认账户")
            case "update_credit_card":
                let limit = parseDecimal(args["credit_limit"])
                let billingDay = parseInt(args["billing_day"])
                let dueDay = parseInt(args["due_day"])
                let leadDays = parseInt(args["reminder_lead_days"])
                try repo.updateAccount(
                    target,
                    billingDay: billingDay,
                    dueDay: dueDay,
                    creditLimit: limit.map { .some($0) },
                    dueReminderEnabled: leadDays != nil ? true : nil,
                    dueReminderLeadDays: leadDays
                )
                return applied(action: "manage_account", summary: "已更新信用卡「\(target.name)」的账单/还款配置")
            default:
                return errorOutput(action: "manage_account", message: "不支持的账户子动作：\(sub)")
            }
        } catch {
            return errorOutput(action: "manage_account", message: error.localizedDescription)
        }
    }

    // MARK: - 分类管理（新建 / 重命名）

    @MainActor
    private static func handleManageCategory(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let sub = ((args["sub_action"] as? String) ?? "create").lowercased()
        let name = ((args["category"] as? String) ?? (args["name"] as? String) ?? (args["target_keyword"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return needsClarification(action: "manage_category", message: "请告诉我要操作的分类名称。")
        }
        let type: TransactionType = ((args["category_type"] as? String)?.lowercased() == "income") ? .income : .expense
        let repo = FinanceRepository.shared

        do {
            switch sub {
            case "create":
                var parentId: UUID? = nil
                if let parentName = (args["parent_category"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !parentName.isEmpty {
                    let topLevel = try await repo.getTopLevelCategories(by: type)
                    parentId = topLevel.first(where: { $0.name.lowercased() == parentName.lowercased() })?.id
                        ?? topLevel.first(where: { $0.name.lowercased().contains(parentName.lowercased()) })?.id
                }
                let created = try await repo.addCategory(
                    name: name,
                    icon: "tag",
                    color: "#6B7280",
                    type: type,
                    parentId: parentId
                )
                return applied(action: "manage_category", summary: "已创建\(type == .income ? "收入" : "支出")分类「\(created.name)」")
            case "rename":
                let newName = ((args["new_name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !newName.isEmpty else {
                    return needsClarification(action: "manage_category", message: "请告诉我要把分类「\(name)」改成什么名称。")
                }
                guard let target = matchFinanceCategory(named: name, type: nil) else {
                    return notFound(action: "manage_category", message: "未找到分类「\(name)」。")
                }
                try await repo.updateCategory(target, updates: CategoryUpdates(name: newName))
                return applied(action: "manage_category", summary: "已将分类「\(name)」重命名为「\(newName)」")
            default:
                return errorOutput(action: "manage_category", message: "不支持的分类子动作：\(sub)")
            }
        } catch {
            return errorOutput(action: "manage_category", message: error.localizedDescription)
        }
    }

    // MARK: - 财务查找与字段映射辅助

    @MainActor
    private static func findRecentTransactions(
        keyword: String,
        targetDate: String?,
        expenseOnly: Bool
    ) async -> [Transaction] {
        let calendar = Calendar.current
        let now = Date()
        let start: Date
        let end: Date
        if let targetDate, let d = parseDateTimeString(targetDate) {
            start = calendar.startOfDay(for: d)
            end = calendar.date(byAdding: .day, value: 1, to: start) ?? now
        } else {
            start = calendar.date(byAdding: .day, value: -90, to: now) ?? now
            end = now
        }
        let recent = ((try? await FinanceRepository.shared.getTransactions(from: start, to: end)) ?? [])
            .sorted { $0.date > $1.date }
        let lowerKw = keyword.lowercased()
        return recent.filter { tx in
            if expenseOnly && tx.transactionType != .expense { return false }
            guard !lowerKw.isEmpty else { return true }
            let noteHit = (tx.note ?? "").lowercased().contains(lowerKw)
            let catHit = (tx.category?.name ?? "").lowercased().contains(lowerKw)
            return noteHit || catHit
        }
    }

    @MainActor
    private static func matchFinanceAccount(named name: String, includeArchived: Bool = false) -> Account? {
        let accounts = FinanceRepository.shared.getAccounts(includeArchived: includeArchived)
        let lower = name.lowercased()
        return accounts.first(where: { $0.name.lowercased() == lower })
            ?? accounts.first(where: { $0.name.lowercased().contains(lower) || lower.contains($0.name.lowercased()) })
    }

    @MainActor
    private static func matchFinanceCategory(named name: String, type: TransactionType?) -> Category? {
        let all = FinanceRepository.shared.getAllCategoriesSync().filter { cat in
            guard let type else { return true }
            return cat.transactionType == type
        }
        let lower = name.lowercased()
        return all.first(where: { $0.name.lowercased() == lower })
            ?? all.first(where: { $0.name.lowercased().contains(lower) })
    }

    @MainActor
    private static func formatTxSummary(_ tx: Transaction) -> String {
        let amt = tx.amount.doubleValue
        let note = (tx.note?.isEmpty == false) ? tx.note! : (tx.category?.name ?? "账单")
        return "\(note) ¥\(String(format: "%.2f", amt))"
    }

    /// 将 `manage_finance` 工具参数映射为 `IntentRouter` 字段。
    /// 关键对齐：`category` 同步写入 `categoryCandidate`，确保触发四级智能分类匹配而非直接落待分类。
    nonisolated static func buildManageFinanceFields(action: String, args: [String: Any]) -> [String: String] {
        var fields: [String: String] = [:]
        if let amountStr = formattedNumericString(args["amount"]) {
            fields["amount"] = amountStr
        }
        if let cat = args["category"] as? String, !cat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = cat.trimmingCharacters(in: .whitespacesAndNewlines)
            if let (primary, sub) = splitCompositeCategoryPath(trimmed) {
                fields["primaryCategory"] = primary
                fields["subCategory"] = sub
                fields["category"] = sub
                fields["categoryCandidate"] = sub
                fields["semanticCategoryHint"] = primary
            } else {
                fields["category"] = trimmed
                fields["categoryCandidate"] = trimmed
                fields["semanticCategoryHint"] = trimmed
            }
        }
        if let note = args["note"] as? String, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["note"] = note.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let date = args["date"] as? String, !date.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normalized = normalizeRelativeDateToken(date)
            fields["date"] = normalized
            fields["transactionDate"] = normalized
        }
        if let account = args["account"] as? String, !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = account.trimmingCharacters(in: .whitespacesAndNewlines)
            fields["account"] = trimmed
            fields["accountName"] = trimmed
            fields["accountCandidate"] = trimmed
        }
        if let period = args["budget_period"] as? String, !period.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["period"] = period.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let project = args["project"] as? String, !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["projectCandidate"] = project.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let periodsStr = formattedNumericString(args["installment_periods"]),
           let periods = Int(periodsStr), periods > 1 {
            fields["installmentEnabled"] = "true"
            fields["installmentPeriods"] = String(periods)
            if let feeStr = formattedNumericString(args["installment_fee_per_period"]) {
                fields["installmentFeePerPeriod"] = feeStr
            }
            if let firstDue = args["installment_first_due_date"] as? String,
               !firstDue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fields["installmentFirstDueDate"] = normalizeRelativeDateToken(firstDue)
            }
        }
        _ = action
        return fields
    }

    /// 拆解模型可能输出的父子复合科目路径（如「日常/烟酒」「日常 - 烟酒」「日常 > 烟酒」「日常（烟酒）」）。
    /// 非复合路径返回 nil，交由下游按二级精确命中或一级语义命中处理。
    nonisolated static func splitCompositeCategoryPath(_ raw: String) -> (primary: String, sub: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 括号形态：「一级（二级）」或「一级(二级)」
        if let range = trimmed.range(of: #"^([^（(]+?)\s*[（(]([^）)]+?)[）)]$"#, options: .regularExpression) {
            let matched = String(trimmed[range])
            if let openIdx = matched.firstIndex(where: { $0 == "（" || $0 == "(" }),
               let closeIdx = matched.lastIndex(where: { $0 == "）" || $0 == ")" }),
               openIdx < closeIdx {
                let primary = matched[..<openIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                let sub = matched[matched.index(after: openIdx)..<closeIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                if !primary.isEmpty, !sub.isEmpty, !sub.contains("、"), !sub.contains(",") {
                    return (primary, sub)
                }
            }
        }

        // 分隔符形态：「一级/二级」「一级->二级」「一级>二级」「一级 - 二级」「一级—二级」「一级 · 二级」「一级·二级」「一级-二级」「一级：二级」
        for sep in ["->", "→", "/", ">", "—", " - ", " · "] {
            if let sepRange = trimmed.range(of: sep) {
                let primary = trimmed[..<sepRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let sub = trimmed[sepRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !primary.isEmpty, !sub.isEmpty, !sub.contains("、"), !sub.contains(",") {
                    return (primary, sub)
                }
            }
        }

        // 无空格短分隔符（「人情-送礼」「人情·送礼」「人情：送礼」）：要求至少一侧含中文，避免误拆英文连字符词（如 T-shirt / Wi-Fi）
        for sep in ["·", "-", "：", ":"] {
            if let sepRange = trimmed.range(of: sep) {
                let primary = trimmed[..<sepRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let sub = trimmed[sepRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                let hasCJK = (primary + sub).unicodeScalars.contains { scalar in
                    (0x4E00...0x9FFF).contains(scalar.value)
                }
                if hasCJK, !primary.isEmpty, !sub.isEmpty, !sub.contains("、"), !sub.contains(",") {
                    return (primary, sub)
                }
            }
        }
        return nil
    }
}
