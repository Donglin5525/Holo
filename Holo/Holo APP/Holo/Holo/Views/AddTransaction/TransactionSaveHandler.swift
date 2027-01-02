//
//  TransactionSaveHandler.swift
//  Holo
//
//  AddTransactionSheet 保存/删除/复制/表达式计算逻辑
//

import SwiftUI
import CoreData
import os

private let logger = Logger(subsystem: "com.holo.app", category: "TransactionSaveHandler")

// MARK: - Save / Delete / Copy

extension AddTransactionSheet {

    /// 保存被拦截（金额/分类缺失等）：明确告诉用户卡在哪，而不是静默无反应。
    /// 计算器 ✓、右上 ✓、下拉保存共用这一条反馈路径。
    func signalSaveBlocked(reason: String) {
        guard !isSaving else { return }
        onboardingTrace?.record(.failed)
        HoloToastCenter.shared.show(reason, type: .warning)
        // 减少动态效果：不抖动，仅靠上面的 Toast 说明原因
        #if canImport(UIKit)
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        #else
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
        let shake: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.45)
        withAnimation(shake) {
            saveBlockShake += 1
        }
    }

    /// 编辑对象是否已被删除（转分期/取消分期路径会删掉原交易）。
    /// 此时复位任何 @State 都会触发表单 body 重读已删对象字段而闪退，
    /// 与 isDeleting「成功路径不复位」同一机制。
    private var isEditingTransactionGone: Bool {
        guard let transaction = editingTransaction else { return false }
        return transaction.isDeleted || transaction.managedObjectContext == nil
    }

    /// 编辑时的项目挂靠三态：与原值一致 = 不修改（nil）；不一致 = 改挂 / 解除（.some(id?)）
    func projectUpdateTriState(for transaction: Transaction) -> UUID?? {
        let target = selectedProject?.id
        return transaction.financeProjectId == target ? nil : .some(target)
    }

    /// 保存交易
    func saveTransaction() {
        guard !isSaving else { return }
        // 若名称框正处于未确认拼音组字态，先同步收焦以提交未上屏字符，避免直接点保存时丢字
        if isNoteFocused {
            #if canImport(UIKit)
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            #elseif canImport(AppKit)
            NSApp.keyWindow?.makeFirstResponder(nil)
            #endif
        }
        onboardingTrace?.record(.save)
        let motionOperationID = UUID()
        // 保存前先计算表达式（如果有）
        calculateExpression()

        // 获取金额（取绝对值，因为类型由 transactionType 决定）
        let absoluteAmountString = displayAmountString
        guard let amount = Decimal(string: absoluteAmountString), amount > 0,
              absoluteAmountString != "0" else {
            signalSaveBlocked(reason: String(localized: "请先输入金额"))
            return
        }

        // 退款关联态走独立保存路径（分类沿用原支出，不要求本单选分类）
        if editingTransaction == nil, let link = refundLink {
            Task { await saveLinkedRefundAsync(link, amount: amount) }
            return
        }

        guard let category = selectedCategory, category.isSubCategory else {
            signalSaveBlocked(reason: String(localized: "请先选择具体分类"))
            return
        }

        isSaving = true

        Task {
            var savedTransaction: Transaction?

            do {
                let account: Account
                if let selected = selectedAccount {
                    account = selected
                } else if let defaultAcc = try await repository.getDefaultAccount() {
                    account = defaultAcc
                } else {
                    isSaving = false
                    return
                }

                if let transaction = editingTransaction {
                    let editedTransactionID = transaction.id
                    let wasInstallment = transaction.isInstallment

                    if isInstallment && !wasInstallment {
                        // 普通交易 → 转为分期：当前金额作为总金额
                        try await repository.deleteTransaction(transaction)
                        let fee = Decimal(string: feePerPeriod) ?? 0
                        savedTransaction = try await repository.addInstallmentTransactions(
                            totalAmount: amount,
                            feePerPeriod: fee,
                            periods: installmentPeriods,
                            type: transactionType,
                            category: category,
                            account: account,
                            startDate: selectedDate,
                            note: note.isEmpty ? nil : note,
                            remark: remark.isEmpty ? nil : remark,
                            tags: selectedTags.isEmpty ? nil : selectedTags,
                            financeProject: selectedProject
                        ).first
                    } else if !isInstallment && wasInstallment {
                        // 分期 → 取消分期：删除整组，创建单笔（当前金额作为单笔金额）
                        if let groupId = transaction.installmentGroupId {
                            try await repository.deleteInstallmentGroup(groupId: groupId)
                        }
                        savedTransaction = try await repository.addTransaction(
                            amount: amount,
                            type: transactionType,
                            category: category,
                            account: account,
                            date: selectedDate,
                            note: note.isEmpty ? nil : note,
                            remark: remark.isEmpty ? nil : remark,
                            tags: selectedTags.isEmpty ? nil : selectedTags,
                            financeProject: selectedProject
                        )
                    } else if isInstallment && wasInstallment {
                        // 分期 → 修改分期参数：原组就地更新，保留交易 ID
                        if let groupId = transaction.installmentGroupId {
                            let originalIndex = max(Int(transaction.installmentIndex), 1)
                            let groupStartDate = Calendar.current.date(
                                byAdding: .month,
                                value: -(originalIndex - 1),
                                to: selectedDate
                            ) ?? selectedDate
                            // 编辑态金额框 = 每期；仓库接口收总额 = 每期 × 期数（与预览同一份算法）
                            let fee = Decimal(string: feePerPeriod) ?? 0
                            let newTotal = InstallmentAmountSemantics.breakdown(
                                amountInBox: amount,
                                feePerPeriod: fee,
                                periods: installmentPeriods,
                                isEditingInstallment: true
                            ).totalBase
                            let updated = try await repository.updateInstallmentTransactions(
                                groupId: groupId,
                                totalAmount: newTotal,
                                feePerPeriod: fee,
                                periods: installmentPeriods,
                                type: transactionType,
                                category: category,
                                account: account,
                                startDate: groupStartDate,
                                note: note.isEmpty ? nil : note,
                                remark: remark.isEmpty ? nil : remark,
                                tags: selectedTags
                            )
                            // 缩期时正在编辑的那笔可能已被删除，须用预先捕获的 ID 比对，
                            // 不能在闭包里读已删对象的属性
                            savedTransaction = updated.first(where: { $0.id == editedTransactionID }) ?? updated.first

                            // 项目挂靠变更整组同步（分期组整体同挂一个项目）
                            let targetId = selectedProject?.id
                            if transaction.financeProjectId != targetId {
                                let group = try await repository.getInstallmentGroup(groupId: groupId)
                                if let project = selectedProject {
                                    try FinanceProjectRepository.shared.attach(group, to: project)
                                } else {
                                    try FinanceProjectRepository.shared.detach(group)
                                }
                            }
                        }
                    } else {
                        // 普通编辑（无分期变更）
                        let oldCategory = transaction.category
                        var updates = TransactionUpdates()
                        updates.amount = amount
                        updates.type = transactionType
                        updates.category = category
                        updates.account = account
                        // 空串原样传给数据层按约定清空；这里转 nil 会变成「不修改」，备注就删不掉了
                        updates.note = note
                        updates.remark = remark
                        updates.date = selectedDate
                        updates.tags = selectedTags
                        updates.financeProjectId = projectUpdateTriState(for: transaction)

                        try await repository.updateTransaction(transaction, updates: updates)
                        savedTransaction = transaction

                        learnCategoryMappingIfNeeded(
                            transaction: transaction,
                            oldCategory: oldCategory,
                            newCategory: category
                        )
                    }
                } else if isInstallment {
                    let fee = Decimal(string: feePerPeriod) ?? 0
                    savedTransaction = try await repository.addInstallmentTransactions(
                        totalAmount: amount,
                        feePerPeriod: fee,
                        periods: installmentPeriods,
                        type: transactionType,
                        category: category,
                        account: account,
                        startDate: selectedDate,
                        note: note.isEmpty ? nil : note,
                        remark: remark.isEmpty ? nil : remark,
                        tags: selectedTags.isEmpty ? nil : selectedTags,
                        financeProject: selectedProject
                    ).first
                } else {
                    savedTransaction = try await repository.addTransaction(
                        amount: amount,
                        type: transactionType,
                        category: category,
                        account: account,
                        date: selectedDate,
                        note: note.isEmpty ? nil : note,
                        remark: remark.isEmpty ? nil : remark,
                        tags: selectedTags.isEmpty ? nil : selectedTags,
                        financeProject: selectedProject
                    )
                    learnManualHabitIfNeeded(note: note, type: transactionType, category: category)
                }

                await attachPendingReceipts(to: savedTransaction)

                if editingTransaction == nil, let savedTransaction {
                    HoloMotionFeedbackCenter.shared.saved(savedTransaction.id, domain: .finance, operationID: motionOperationID)
                }
                HapticManager.success()
                onSave(savedTransaction)
                dismiss()
                // 首次新建记账成功后补一次通知说明页（只出现一次；编辑已有交易不触发）
                if editingTransaction == nil, savedTransaction != nil {
                    NotificationPermissionCoordinator.shared.presentPrimerAfterFirstBooking()
                }

            } catch {
                onboardingTrace?.record(.failed)
                logger.error("保存失败：\(error.localizedDescription)")
                HoloToastCenter.shared.show(saveFailureMessage(for: error), type: .error)
            }

            // 编辑对象已删（转分期/取消分期）时不复位：复位会触发表单 body 重读已删对象而闪退
            if !isEditingTransactionGone {
                isSaving = false
            }
        }
    }

    /// 异步保存交易（用于下拉刷新）
    func saveTransactionAsync() async {
        guard !isSaving else { return }
        onboardingTrace?.record(.save)
        await MainActor.run { calculateExpression() }
        let motionOperationID = UUID()
        let absoluteAmountString = displayAmountString
        guard let amount = Decimal(string: absoluteAmountString), amount > 0,
              absoluteAmountString != "0" else {
            await MainActor.run { signalSaveBlocked(reason: String(localized: "请先输入金额")) }
            return
        }

        // 退款关联态走独立保存路径（分类沿用原支出，不要求本单选分类）
        if editingTransaction == nil, let link = refundLink {
            await saveLinkedRefundAsync(link, amount: amount)
            return
        }

        guard let category = selectedCategory, category.isSubCategory else {
            await MainActor.run { signalSaveBlocked(reason: String(localized: "请先选择具体分类")) }
            return
        }

        await MainActor.run {
            isSaving = true
        }

        var savedTransaction: Transaction?

        do {
            let account: Account
            if let selected = selectedAccount {
                account = selected
            } else if let defaultAcc = try await repository.getDefaultAccount() {
                account = defaultAcc
            } else {
                await MainActor.run {
                    isSaving = false
                    signalSaveBlocked(reason: String(localized: "请先创建或选择一个账户"))
                }
                return
            }

            if let transaction = editingTransaction {
                let editedTransactionID = transaction.id
                let wasInstallment = transaction.isInstallment

                if isInstallment && !wasInstallment {
                    // 普通交易 → 转为分期
                    try await repository.deleteTransaction(transaction)
                    let fee = Decimal(string: feePerPeriod) ?? 0
                    savedTransaction = try await repository.addInstallmentTransactions(
                        totalAmount: amount,
                        feePerPeriod: fee,
                        periods: installmentPeriods,
                        type: transactionType,
                        category: category,
                        account: account,
                        startDate: selectedDate,
                        note: note.isEmpty ? nil : note,
                        remark: remark.isEmpty ? nil : remark,
                        tags: selectedTags.isEmpty ? nil : selectedTags,
                        financeProject: selectedProject
                    ).first
                } else if !isInstallment && wasInstallment {
                    // 分期 → 取消分期
                    if let groupId = transaction.installmentGroupId {
                        try await repository.deleteInstallmentGroup(groupId: groupId)
                    }
                    savedTransaction = try await repository.addTransaction(
                        amount: amount,
                        type: transactionType,
                        category: category,
                        account: account,
                        date: selectedDate,
                        note: note.isEmpty ? nil : note,
                        remark: remark.isEmpty ? nil : remark,
                        tags: selectedTags.isEmpty ? nil : selectedTags,
                        financeProject: selectedProject
                    )
                } else if isInstallment && wasInstallment {
                    // 分期 → 修改分期参数：原组就地更新，保留交易 ID
                    if let groupId = transaction.installmentGroupId {
                        let originalIndex = max(Int(transaction.installmentIndex), 1)
                        let groupStartDate = Calendar.current.date(
                            byAdding: .month,
                            value: -(originalIndex - 1),
                            to: selectedDate
                        ) ?? selectedDate
                        // 编辑态金额框 = 每期；仓库接口收总额 = 每期 × 期数（与预览同一份算法）
                        let fee = Decimal(string: feePerPeriod) ?? 0
                        let newTotal = InstallmentAmountSemantics.breakdown(
                            amountInBox: amount,
                            feePerPeriod: fee,
                            periods: installmentPeriods,
                            isEditingInstallment: true
                        ).totalBase
                        let updated = try await repository.updateInstallmentTransactions(
                            groupId: groupId,
                            totalAmount: newTotal,
                            feePerPeriod: fee,
                            periods: installmentPeriods,
                            type: transactionType,
                            category: category,
                            account: account,
                            startDate: groupStartDate,
                            note: note.isEmpty ? nil : note,
                            remark: remark.isEmpty ? nil : remark,
                            tags: selectedTags
                        )
                        // 缩期时正在编辑的那笔可能已被删除，须用预先捕获的 ID 比对
                        savedTransaction = updated.first(where: { $0.id == editedTransactionID }) ?? updated.first

                        // 项目挂靠变更整组同步（分期组整体同挂一个项目）
                        let targetId = selectedProject?.id
                        if transaction.financeProjectId != targetId {
                            let group = try await repository.getInstallmentGroup(groupId: groupId)
                            if let project = selectedProject {
                                try FinanceProjectRepository.shared.attach(group, to: project)
                            } else {
                                try FinanceProjectRepository.shared.detach(group)
                            }
                        }
                    }
                } else {
                    // 普通编辑（无分期变更）
                    let oldCategory = transaction.category
                    var updates = TransactionUpdates()
                    updates.amount = amount
                    updates.type = transactionType
                    updates.category = category
                    updates.account = account
                    // 空串原样传给数据层按约定清空；这里转 nil 会变成「不修改」，备注就删不掉了
                    updates.note = note
                    updates.remark = remark
                    updates.date = selectedDate
                    updates.tags = selectedTags
                    updates.financeProjectId = projectUpdateTriState(for: transaction)

                    try await repository.updateTransaction(transaction, updates: updates)
                    savedTransaction = transaction

                    learnCategoryMappingIfNeeded(
                        transaction: transaction,
                        oldCategory: oldCategory,
                        newCategory: category
                    )
                }
            } else if isInstallment {
                let fee = Decimal(string: feePerPeriod) ?? 0
                savedTransaction = try await repository.addInstallmentTransactions(
                    totalAmount: amount,
                    feePerPeriod: fee,
                    periods: installmentPeriods,
                    type: transactionType,
                    category: category,
                    account: account,
                    startDate: selectedDate,
                    note: note.isEmpty ? nil : note,
                    remark: remark.isEmpty ? nil : remark,
                    tags: selectedTags.isEmpty ? nil : selectedTags,
                    financeProject: selectedProject
                ).first
            } else {
                savedTransaction = try await repository.addTransaction(
                    amount: amount,
                    type: transactionType,
                    category: category,
                    account: account,
                    date: selectedDate,
                    note: note.isEmpty ? nil : note,
                    remark: remark.isEmpty ? nil : remark,
                    tags: selectedTags.isEmpty ? nil : selectedTags,
                    financeProject: selectedProject
                )
                learnManualHabitIfNeeded(note: note, type: transactionType, category: category)
            }

            await attachPendingReceipts(to: savedTransaction)

            await MainActor.run {
                if editingTransaction == nil, let savedTransaction {
                    HoloMotionFeedbackCenter.shared.saved(savedTransaction.id, domain: .finance, operationID: motionOperationID)
                }
                HapticManager.success()
                onSave(savedTransaction)
                dismiss()
                // 首次新建记账成功后补一次通知说明页（只出现一次；编辑已有交易不触发）
                if editingTransaction == nil, savedTransaction != nil {
                    NotificationPermissionCoordinator.shared.presentPrimerAfterFirstBooking()
                }
            }

        } catch {
            onboardingTrace?.record(.failed)
            logger.error("保存失败：\(error.localizedDescription)")
            await MainActor.run {
                HoloToastCenter.shared.show(saveFailureMessage(for: error), type: .error)
            }
        }

        await MainActor.run {
            // 编辑对象已删（转分期/取消分期）时不复位：复位会触发表单 body 重读已删对象而闪退
            if !isEditingTransactionGone {
                isSaving = false
            }
        }
    }

    /// 退款关联态保存：落退款笔冲减原支出。原支出按 id 重新取回——
    /// 弹层开着期间它可能被其他设备同步删除
    func saveLinkedRefundAsync(_ link: RefundLink, amount: Decimal) async {
        guard !isSaving else { return }
        guard amount <= link.refundable else {
            signalSaveBlocked(reason: String(localized: "超过可退余额 ¥\(link.refundable.formattedAsCurrency())"))
            return
        }
        guard let original = repository.findTransaction(by: link.originalId) else {
            onboardingTrace?.record(.failed)
            unlinkRefund()
            HoloToastCenter.shared.show(String(localized: "原支出已不存在，已取消关联"), type: .warning)
            return
        }

        isSaving = true
        let motionOperationID = UUID()

        do {
            let account: Account
            if let selected = selectedAccount {
                account = selected
            } else if let defaultAcc = try await repository.getDefaultAccount() {
                account = defaultAcc
            } else {
                isSaving = false
                return
            }

            // 退款笔名称固定沿用原支出（列表里能对上原消费）；本单填的名称与补充备注并入备注，
            // 名称只是「退款」「退货」这类触发词时不并入（纯噪音）
            let nameForRemark = RefundSemantics.strippingKeywords(from: note).isEmpty ? "" : note
            let remarkParts = [nameForRemark, remark]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            let saved = try await repository.addRefundTransaction(
                original: original,
                amount: amount,
                date: selectedDate,
                account: account,
                remark: remarkParts.isEmpty ? nil : remarkParts.joined(separator: " · ")
            )

            await attachPendingReceipts(to: saved)

            HoloMotionFeedbackCenter.shared.saved(saved.id, domain: .finance, operationID: motionOperationID)
            HapticManager.success()
            onSave(saved)
            dismiss()
        } catch {
            onboardingTrace?.record(.failed)
            logger.error("退款保存失败：\(error.localizedDescription)")
            HoloToastCenter.shared.show(saveFailureMessage(for: error), type: .error)
        }

        isSaving = false
    }

    /// 保存失败文案：金额护栏类业务错误如实说明原因（重试无用），其余统一兜底
    func saveFailureMessage(for error: Error) -> String {
        if let financeError = error as? FinanceError {
            switch financeError {
            case .refundExceedsOriginal, .originalBelowRefunded, .typeChangeWithRefunds:
                return financeError.localizedDescription
            default:
                break
            }
        }
        return String(localized: "保存失败，请重试")
    }

    /// 删除交易（仅编辑模式）
    func deleteTransaction() {
        guard let transaction = editingTransaction else { return }

        isDeleting = true

        Task {
            do {
                try await repository.deleteTransaction(transaction)
                onSave(nil)
                dismiss()
                // 成功路径不把 isDeleting 翻回：交易已删，翻转会触发表单
                // body 重读已删对象的字段而闪退；仅失败时恢复可交互
            } catch {
                logger.error("删除失败: \(error.localizedDescription)")
                await MainActor.run {
                    isDeleting = false
                    HoloToastCenter.shared.show(String(localized: "删除失败，请稍后重试"), type: .error)
                }
            }
        }
    }

    /// 从编辑页面复制交易到指定日期
    func performCopyFromEditPage(targetDate: Date) {
        calculateExpression()

        let absoluteAmountString = displayAmountString
        guard let amount = Decimal(string: absoluteAmountString), amount > 0,
              absoluteAmountString != "0",
              let category = selectedCategory,
              category.isSubCategory else {
            signalSaveBlocked(reason: selectedCategory?.isSubCategory == true ? String(localized: "请先输入金额") : String(localized: "请先选择具体分类"))
            return
        }

        Task {
            do {
                let account: Account
                if let selected = selectedAccount {
                    account = selected
                } else if let defaultAcc = try await repository.getDefaultAccount() {
                    account = defaultAcc
                } else {
                    await MainActor.run {
                        signalSaveBlocked(reason: String(localized: "请先创建或选择一个账户"))
                    }
                    return
                }

                _ = try await repository.addTransaction(
                    amount: amount,
                    type: transactionType,
                    category: category,
                    account: account,
                    date: targetDate,
                    note: note.isEmpty ? nil : note,
                    remark: remark.isEmpty ? nil : remark,
                    tags: selectedTags.isEmpty ? editingTransaction?.tags : selectedTags,
                    // 复制交易沿用原交易的项目挂靠
                    financeProject: editingTransaction?.financeProjectId.flatMap {
                        FinanceProjectRepository.shared.findProject(by: $0)
                    }
                )

                await MainActor.run {
                    HapticManager.success()
                    HoloToastCenter.shared.show(String(localized: "已复制一笔到所选日期"), type: .success)
                    onSave(nil)
                }
            } catch {
                logger.error("复制交易失败: \(error)")
                await MainActor.run {
                    HoloToastCenter.shared.show(String(localized: "复制失败，请稍后重试"), type: .error)
                }
            }
        }
    }
}

// MARK: - 表达式计算

extension AddTransactionSheet {

    /// 计算表达式结果（求值与格式化见 AmountMath；失败保留原表达式）
    func calculateExpression() {
        let resolved = AmountMath.resolve(amountString)
        if resolved != amountString {
            amountString = resolved
        } else if AmountMath.containsOperator(amountString) {
            logger.error("表达式计算失败: \(amountString)")
        }
    }

    /// 格式化金额：四舍五入到2位小数
    func formatAmount(_ amount: Decimal) -> String {
        AmountMath.format(amount)
    }

    /// 当用户修改分类时，学习映射关系
    /// 覆盖三种场景：
    /// 1. "待分类"交易改为具体分类（优先学交易名称/商户名，其次回退 AI 候选词）
    /// 2. AI 创建的交易被用户修改分类（二次纠错学习，优先学交易名称/商户名）
    /// 3. 手动记账修改分类后，若同名称已稳定归入同一分类 ≥ 2 次，自动沉淀习惯
    func learnCategoryMappingIfNeeded(
        transaction: Transaction,
        oldCategory: Category?,
        newCategory: Category
    ) {
        let categoryNames = FinanceRepository.shared.resolveCategoryNames(from: newCategory)
        let targetSub = categoryNames.sub ?? categoryNames.primary
        let trimmedNote = transaction.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // 场景 1：待分类 → 具体分类
        if let oldCategory = oldCategory,
           [FinancePendingCategory.currentName, FinancePendingCategory.legacyName].contains(oldCategory.name),
           ![FinancePendingCategory.currentName, FinancePendingCategory.legacyName].contains(newCategory.name),
           let candidateInfo = CategoryLearnedMapping.lookupTransactionCandidate(
               transactionId: transaction.id
           ) {
            let anchor = !trimmedNote.isEmpty ? trimmedNote : candidateInfo.candidate
            CategoryLearnedMapping.record(
                candidate: anchor,
                type: candidateInfo.type,
                targetPrimary: categoryNames.primary,
                targetSub: targetSub
            )
            CategoryLearnedMapping.removeTransactionCandidate(transactionId: transaction.id)
        }

        // 场景 2：AI 创建交易的分类纠错学习（优先学商户名/交易名称，其次学 AI 原始候选词）
        if transaction.isAICreated,
           let oldCategory = oldCategory,
           oldCategory != newCategory {
            let anchor = [trimmedNote, transaction.aiCandidate?.trimmingCharacters(in: .whitespacesAndNewlines)]
                .compactMap { $0 }
                .first { !$0.isEmpty }
            if let anchor {
                CategoryLearnedMapping.record(
                    candidate: anchor,
                    type: transaction.transactionType,
                    targetPrimary: categoryNames.primary,
                    targetSub: targetSub
                )
            }
        }

        // 场景 3：手动交易改分类后检查重复习惯
        if !transaction.isAICreated, !trimmedNote.isEmpty {
            learnManualHabitIfNeeded(note: trimmedNote, type: transaction.transactionType, category: newCategory)
        }
    }

    /// 手动记账自动沉淀：同一名称重复归入同一分类 ≥ 2 次时自动写入 AI 分类记忆
    func learnManualHabitIfNeeded(
        note: String,
        type: TransactionType,
        category: Category
    ) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              ![FinancePendingCategory.currentName, FinancePendingCategory.legacyName].contains(category.name)
        else { return }
        let names = FinanceRepository.shared.resolveCategoryNames(from: category)
        CategoryLearnedMapping.recordManualHabitIfQualified(
            note: trimmed,
            type: type,
            targetPrimary: names.primary,
            targetSub: names.sub ?? names.primary
        )
    }
}
