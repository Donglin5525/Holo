//
//  TransactionStateManager.swift
//  Holo
//
//  AddTransactionSheet 状态管理 — 数据加载、计算属性、快捷标签
//

import SwiftUI

// MARK: - 数据加载

extension AddTransactionSheet {

    /// 从交易填充数据（编辑模式）
    func populateFromTransaction(_ transaction: Transaction) {
        transactionType = transaction.transactionType
        let absoluteAmount = abs(transaction.amount.decimalValue)
        amountString = formatAmount(absoluteAmount)
        selectedCategory = transaction.category
        selectedAccount = transaction.account
        // 收支都可挂靠（2026-10-04 定稿）：编辑回填原挂靠，退款笔照常回填其继承挂靠
        selectedProject = transaction.financeProjectId.flatMap {
            FinanceProjectRepository.shared.findProject(by: $0)
        }
        selectedTags = transaction.tags ?? []
        note = InstallmentNoteSanitizer.clean(transaction.note) ?? ""
        remark = transaction.remark ?? ""
        selectedDate = transaction.date

        // 分期状态初始化：金额框回填的是「这一期的实付额」，即编辑态的金额口径是每期——
        // 保存按每期 × 期数，预览同一份算法（见 InstallmentAmountSemantics）
        if transaction.isInstallment {
            isInstallment = true
            installmentPeriods = max(Int(transaction.installmentTotal), 2)
            // 无法从存储数据恢复原始手续费，默认 0
        }
    }

    /// 加载默认/上次选择的账户（新增模式）
    func loadDefaultAccount() {
        if let lastId = lastSelectedAccountId,
           let uuid = UUID(uuidString: lastId) {
            let accounts = FinanceRepository.shared.getAccounts(includeArchived: false)
            if let matched = accounts.first(where: { $0.id == uuid }) {
                selectedAccount = matched
                return
            }
        }
        selectedAccount = FinanceRepository.shared.getDefaultAccountSync()
    }

    /// 加载默认/上次挂靠的项目（新增模式）
    /// 优先级：项目详情页预设 > 上次挂靠的项目（须仍为进行中）> 不挂
    func loadDefaultProject() {
        if let preset = presetFinanceProject {
            selectedProject = preset
            return
        }
        if let lastId = lastSelectedFinanceProjectId,
           let uuid = UUID(uuidString: lastId),
           let project = FinanceProjectRepository.shared.findProject(by: uuid),
           project.statusEnum == .active {
            selectedProject = project
            return
        }
        selectedProject = nil
    }


}

// MARK: - 快捷标签

extension AddTransactionSheet {

    /// 加载快捷标签数据（金额与名称独立计数，互不挤占；同时缓存全账本名称池供边打字边联想）
    func loadQuickTags(for category: Category?, refreshGlobalNotePool: Bool = false) {
        let repo = FinanceRepository.shared

        let amounts = repo.getHistoricalAmounts(for: category, limit: 8)
        amountTags = amounts.map { item in
            QuickTagItem(
                value: repo.formatAmountTag(item.amount),
                kind: .amount,
                frequency: item.frequency
            )
        }

        baseNoteTags = repo.getSmartNoteSuggestions(for: category, limit: 8)

        if refreshGlobalNotePool || allHistoricalNotes.isEmpty {
            allHistoricalNotes = repo.getAllHistoricalNotesRanked()
        }
    }

    /// 处理快捷标签点击
    func handleQuickTagTap(value: String, kind: QuickTagKind) {
        switch kind {
        case .amount:
            let numericString = value.replacingOccurrences(of: ",", with: "")
            if Decimal(string: numericString) != nil {
                amountString = numericString
            }
            showNumericKeypad = true
        case .note:
            note = value
            isNoteFocused = true
        }
    }
}
