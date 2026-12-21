//
//  AccountTransferSheet.swift
//  Holo
//
//  账户间转账录入 / 编辑页 & 明细查看页（方案 C 精雕纸本版）：
//  - 直接落温润纸底 holoToolBackground，零套卡，0.5pt 发丝线分层；
//  - 打开即弹数字键盘，支持同一键盘原地切换输入转账金额与手续费；
//  - 实时预览双方账户余额 / 信用卡待还变化 + 一行账务定心丸校验；
//  - 新建态日期不带时分秒，明细页显示精确到秒（遵守已拍板口径）；
//  - 空内容直关，有未保存改动走底锚定确认。
//

import SwiftUI
import CoreData
#if canImport(UIKit)
import UIKit
#endif

struct AccountTransferDetailTarget: Identifiable {
    let id: UUID
}

// MARK: - 启动请求载体（供 sheet(item:) 使用）

struct AccountTransferLaunchRequest: Identifiable {
    let id = UUID()
    let presetFromAccount: Account?
    let presetToAccount: Account?
    let presetAmount: Decimal?
    let presetNote: String?
    let editingRecord: FinanceRepository.TransferRecord?

    init(
        presetFromAccount: Account? = nil,
        presetToAccount: Account? = nil,
        presetAmount: Decimal? = nil,
        presetNote: String? = nil,
        editingRecord: FinanceRepository.TransferRecord? = nil
    ) {
        self.presetFromAccount = presetFromAccount
        self.presetToAccount = presetToAccount
        self.presetAmount = presetAmount
        self.presetNote = presetNote
        self.editingRecord = editingRecord
    }
}

// MARK: - 账户间转账录入 / 编辑页

struct AccountTransferSheet: View {
    let request: AccountTransferLaunchRequest
    let onComplete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isNoteFocused: Bool

    private enum ActiveNumericField {
        case amount
        case fee
    }

    private enum AccountPickerSide: Identifiable {
        case from
        case to

        var id: String {
            switch self {
            case .from: return "from"
            case .to: return "to"
            }
        }
    }

    @State private var accounts: [Account] = []
    @State private var balancesByAccountId: [UUID: Decimal] = [:]
    @State private var fromAccountId: UUID?
    @State private var toAccountId: UUID?

    @State private var amountText: String = ""
    @State private var feeText: String = ""
    @State private var date: Date = Date()
    @State private var note: String = ""

    @State private var activeField: ActiveNumericField = .amount
    @State private var showNumericKeypad: Bool = true
    @State private var showDatePicker: Bool = false
    @State private var pickerSide: AccountPickerSide?

    @State private var showDiscardConfirm: Bool = false
    @State private var errorMessage: String?
    @State private var showError: Bool = false
    @State private var isSaving: Bool = false

    /// 初始快照（编辑态用于判断是否改动，支持无改动直关）
    @State private var initialSignature: String = ""

    private var isEditMode: Bool { request.editingRecord != nil }

    private var fromAccount: Account? {
        accounts.first { $0.id == fromAccountId }
    }

    private var toAccount: Account? {
        accounts.first { $0.id == toAccountId }
    }

    private var parsedAmount: Decimal {
        Decimal(string: amountText) ?? 0
    }

    private var parsedFee: Decimal {
        Decimal(string: feeText) ?? 0
    }

    private var canSave: Bool {
        guard !isSaving,
              let from = fromAccount,
              let to = toAccount,
              from.id != to.id else {
            return false
        }
        return parsedAmount > 0 && parsedFee >= 0
    }

    private var currentSignature: String {
        "\(fromAccountId?.uuidString ?? "")|\(toAccountId?.uuidString ?? "")|\(amountText)|\(feeText)|\(Int(date.timeIntervalSince1970 / 60))|\(note.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    private var hasUnsavedChanges: Bool {
        if isEditMode {
            return currentSignature != initialSignature
        }
        let hasAmount = parsedAmount > 0
        let hasFee = parsedFee > 0
        let hasNote = !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasAmount || hasFee || hasNote
    }

    var body: some View {
        ZStack {
            Color.holoToolBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                if accounts.count < 2 {
                    singleAccountEmptyState
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 0) {
                            heroAmountSection
                            routeBand
                            metaRowsSection
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 16)
                    }

                    if showNumericKeypad && !isNoteFocused {
                        numericKeypadTray
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
            .animation(HoloAnimation.quick, value: showNumericKeypad)
            .animation(HoloAnimation.quick, value: isNoteFocused)
        }
        .onAppear {
            loadAccountsAndPrefill()
        }
        .onChange(of: isNoteFocused) { _, focused in
            if focused {
                showNumericKeypad = false
            }
        }
        .sheet(item: $pickerSide) { side in
            accountPickerSheet(for: side)
                .presentationDetents([.medium, .large])
        }
        .holoBottomConfirm(
            isPresented: $showDiscardConfirm,
            title: String(localized: "放弃未保存的转账？"),
            message: String(localized: "当前填写的金额与信息不会被保存。"),
            confirmTitle: String(localized: "放弃"),
            presentation: .overlay
        ) {
            dismiss()
        }
        .alert(String(localized: "保存失败"), isPresented: $showError) {
            Button(String(localized: "确定"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? String(localized: "请稍后重试"))
        }
    }

    // MARK: - 顶部栏

    private var topBar: some View {
        HStack {
            Button {
                handleCloseTap()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.holoToolInset))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "关闭"))

            Spacer()

            Text(isEditMode ? String(localized: "编辑转账") : String(localized: "账户间转账"))
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(Color.holoToolText)

            Spacer()

            // 右侧对称占位；键盘收起时提供顶栏保存入口
            if !showNumericKeypad || isNoteFocused {
                Button {
                    saveTransfer()
                } label: {
                    Text(String(localized: "保存"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(canSave ? Color.holoToolAction : Color.holoToolTextSecondary.opacity(0.45))
                        .frame(minWidth: 32, minHeight: 32)
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
            } else {
                Color.clear.frame(width: 32, height: 32)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    // MARK: - 单账户稀疏空态

    private var singleAccountEmptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(width: 48, height: 1)
                .padding(.bottom, 4)

            Text(String(localized: "至少需要两个账户"))
                .font(.system(size: 18, weight: .medium, design: .serif))
                .foregroundStyle(Color.holoToolText)

            Text(String(localized: "再添加一个银行卡、电子钱包或信用卡后，即可记录账户间互转与还信用卡。"))
                .font(.system(size: 13.5))
                .foregroundStyle(Color.holoToolTextSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)

            Button {
                dismiss()
            } label: {
                Text(String(localized: "返回账户页"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.holoToolText)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .overlay(
                        Capsule().strokeBorder(Color.holoToolText.opacity(0.55), lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
            Spacer()
        }
        .padding(.horizontal, 28)
    }

    // MARK: - 主角大金额区

    private var heroAmountSection: some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("¥")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)

                Text(amountText.isEmpty ? "0" : amountText)
                    .font(.system(size: 46, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(parsedAmount > 0 ? Color.holoToolText : Color.holoToolTextSecondary.opacity(0.45))
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)

                if activeField == .amount && showNumericKeypad && !isNoteFocused {
                    Rectangle()
                        .fill(Color.holoToolAction)
                        .frame(width: 2, height: 34)
                        .offset(y: 2)
                }
            }

            // 一行实时账务定心丸
            reassuranceLine
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 22)
        .padding(.bottom, 18)
        .contentShape(Rectangle())
        .onTapGesture {
            isNoteFocused = false
            activeField = .amount
            showNumericKeypad = true
        }
    }

    private var reassuranceLine: some View {
        Group {
            if parsedFee > 0 {
                Text(String(localized: "转账不计收支 · 仅手续费 \(formatCurrency(parsedFee)) 计入本月支出"))
            } else {
                Text(String(localized: "不计入本月收支统计 · 总资产不变"))
            }
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .foregroundStyle(Color.holoToolTextSecondary)
    }

    // MARK: - 纸本双账户流向带

    private var routeBand: some View {
        VStack(spacing: 0) {
            HoloHairlineDivider()

            HStack(spacing: 8) {
                routeNode(
                    role: String(localized: "转出账户"),
                    account: fromAccount,
                    alignment: .leading,
                    preview: fromBalancePreview
                ) {
                    isNoteFocused = false
                    pickerSide = .from
                }

                Button {
                    swapAccounts()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(width: 32, height: 32)
                        .overlay(
                            Circle().strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "对调转出与转入账户"))

                routeNode(
                    role: String(localized: "转入账户"),
                    account: toAccount,
                    alignment: .trailing,
                    preview: toBalancePreview
                ) {
                    isNoteFocused = false
                    pickerSide = .to
                }
            }
            .padding(.vertical, 16)

            HoloHairlineDivider()
        }
    }

    private func routeNode(
        role: String,
        account: Account?,
        alignment: HorizontalAlignment,
        preview: (before: String, after: String, highlightPositive: Bool)?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: alignment, spacing: 4) {
                Text(role)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.8))

                HStack(spacing: 6) {
                    if alignment == .leading {
                        accountDot(for: account)
                        Text(account?.name ?? String(localized: "选择账户"))
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.holoToolTextSecondary)
                    } else {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Text(account?.name ?? String(localized: "选择账户"))
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)
                        accountDot(for: account)
                    }
                }

                if let preview {
                    HStack(spacing: 3) {
                        Text(preview.before)
                            .foregroundStyle(Color.holoToolTextSecondary)
                        if parsedAmount > 0 || (alignment == .leading && parsedFee > 0) {
                            Text("→")
                                .foregroundStyle(Color.holoToolTextSecondary.opacity(0.7))
                            Text(preview.after)
                                .fontWeight(.medium)
                                .foregroundStyle(preview.highlightPositive ? Color.holoToolSuccess : Color.holoToolText)
                        }
                    }
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                }
            }
            .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .trailing)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func accountDot(for account: Account?) -> some View {
        let color: Color = {
            guard let account else { return Color.holoToolTextSecondary }
            return AccountCardPalette.palette(for: account).accent
        }()
        return Circle()
            .fill(color)
            .frame(width: 8, height: 8)
    }

    private var fromBalancePreview: (before: String, after: String, highlightPositive: Bool)? {
        guard let from = fromAccount else { return nil }
        let base = adjustedBaseBalance(for: from)
        let after = base - (parsedAmount + parsedFee)
        if from.accountType.isCreditCard {
            let beforeText = base < 0 ? String(localized: "待还 \(formatCompact(abs(base)))") : formatCompact(base)
            let afterText = after < 0 ? String(localized: "待还 \(formatCompact(abs(after)))") : formatCompact(after)
            return (beforeText, afterText, false)
        }
        return (formatCompact(base), formatCompact(after), false)
    }

    private var toBalancePreview: (before: String, after: String, highlightPositive: Bool)? {
        guard let to = toAccount else { return nil }
        let base = adjustedBaseBalance(for: to)
        let after = base + parsedAmount
        if to.accountType.isCreditCard {
            let beforeText = base < 0 ? String(localized: "待还 \(formatCompact(abs(base)))") : formatCompact(base)
            let afterText: String
            if base < 0 && after >= 0 {
                afterText = String(localized: "已还清")
            } else if after < 0 {
                afterText = String(localized: "待还 \(formatCompact(abs(after)))")
            } else {
                afterText = formatCompact(after)
            }
            return (beforeText, afterText, true)
        }
        return (formatCompact(base), formatCompact(after), true)
    }

    /// 编辑态下先剔除原笔对双方余额的影响，再叠加新输入金额，确保预览精确
    private func adjustedBaseBalance(for account: Account) -> Decimal {
        var base = balancesByAccountId[account.id] ?? 0
        if let editing = request.editingRecord {
            if editing.fromAccount.renderable?.id == account.id {
                base += (editing.amount + editing.fee)
            }
            if editing.toAccount.renderable?.id == account.id {
                base -= editing.amount
            }
        }
        return base
    }

    // MARK: - 极简无卡属性行

    private var metaRowsSection: some View {
        VStack(spacing: 0) {
            // 手续费行
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "手续费"))
                        .font(.system(size: 14))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    if parsedFee > 0, let from = fromAccount {
                        Text(String(localized: "从\(from.name)另扣，记入「财务费用」"))
                            .font(.system(size: 11))
                            .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
                    }
                }

                Spacer()

                Button {
                    togglePointOnePercentFee()
                } label: {
                    Text("0.1%")
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(parsedFee > 0 ? Color.holoToolAction : Color.holoToolTextSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(parsedFee > 0 ? Color.holoToolAction.opacity(0.10) : Color.clear)
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                parsedFee > 0 ? Color.holoToolAction : Color.holoToolBorder,
                                lineWidth: 0.75
                            )
                        )
                }
                .buttonStyle(.plain)

                Button {
                    isNoteFocused = false
                    activeField = .fee
                    showNumericKeypad = true
                } label: {
                    HStack(spacing: 2) {
                        Text("¥")
                            .font(.system(size: 13))
                        Text(feeText.isEmpty ? "0.00" : feeText)
                            .font(.system(size: 14.5, weight: parsedFee > 0 ? .semibold : .regular))
                            .monospacedDigit()
                        if activeField == .fee && showNumericKeypad && !isNoteFocused {
                            Rectangle()
                                .fill(Color.holoToolAction)
                                .frame(width: 1.5, height: 14)
                        }
                    }
                    .foregroundStyle(
                        (parsedFee > 0 || activeField == .fee) ? Color.holoToolText : Color.holoToolTextSecondary.opacity(0.65)
                    )
                    .frame(minWidth: 78, alignment: .trailing)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(activeField == .fee && showNumericKeypad ? Color.holoToolSurface : Color.holoToolInset)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                activeField == .fee && showNumericKeypad ? Color.holoToolAction : Color.clear,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 12)

            HoloHairlineDivider()

            // 日期行（新建态只展示月日，不带时分秒）
            Button {
                isNoteFocused = false
                withAnimation(HoloAnimation.quick) {
                    showDatePicker.toggle()
                    if showDatePicker {
                        showNumericKeypad = false
                    }
                }
            } label: {
                HStack {
                    Text(String(localized: "日期"))
                        .font(.system(size: 14))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    Text(formattedEntryDate(date))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                }
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDatePicker {
                DatePicker(
                    "",
                    selection: $date,
                    displayedComponents: [.date]
                )
                .datePickerStyle(.graphical)
                .environment(\.locale, SeedLanguage.current.displayLocale)
                .padding(.bottom, 8)
            }

            HoloHairlineDivider()

            // 备注行
            HStack {
                Text(String(localized: "备注"))
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer(minLength: 16)
                TextField(String(localized: "添加备注（选填）"), text: $note)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoToolText)
                    .multilineTextAlignment(.trailing)
                    .focused($isNoteFocused)
            }
            .padding(.vertical, 13)
        }
        .padding(.top, 4)
    }

    // MARK: - 原生感纸本数字键盘

    private var numericKeypadTray: some View {
        VStack(spacing: 8) {
            quickAmountStrip

            VStack(spacing: 7) {
                HStack(spacing: 7) {
                    keypadDigit("1")
                    keypadDigit("2")
                    keypadDigit("3")
                    keypadFn(systemImage: "delete.left") { pressKey(.backspace) }
                }
                HStack(spacing: 7) {
                    keypadDigit("4")
                    keypadDigit("5")
                    keypadDigit("6")
                    keypadFn(title: String(localized: "清零")) { pressKey(.clear) }
                }
                HStack(spacing: 7) {
                    VStack(spacing: 7) {
                        HStack(spacing: 7) {
                            keypadDigit("7")
                            keypadDigit("8")
                            keypadDigit("9")
                        }
                        HStack(spacing: 7) {
                            keypadDigit(".")
                            keypadDigit("0")
                            keypadFn(systemImage: "keyboard.chevron.compact.down") {
                                showNumericKeypad = false
                            }
                        }
                    }

                    Button {
                        saveTransfer()
                    } label: {
                        Text(String(localized: "保存"))
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(canSave ? Color.holoToolOnAction : Color.holoToolTextSecondary.opacity(0.6))
                            .frame(maxWidth: .infinity)
                            .frame(height: 103)
                            .background(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(canSave ? Color.holoToolAction : Color.holoToolInset)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSave)
                    .frame(maxWidth: .infinity)
                    .layoutPriority(-1)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .background(Color.holoToolInset.opacity(0.82))
        .overlay(alignment: .top) {
            HoloHairlineDivider()
        }
    }

    private var quickAmountStrip: some View {
        let items = quickAmountOptions
        return HStack(spacing: 6) {
            ForEach(items, id: \.label) { item in
                Button {
                    activeField = .amount
                    amountText = formatPlainDecimal(item.value)
                    triggerLightHaptic()
                } label: {
                    Text(item.label)
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.holoToolSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var quickAmountOptions: [(label: String, value: Decimal)] {
        if let to = toAccount, to.accountType.isCreditCard {
            let base = adjustedBaseBalance(for: to)
            if base < 0 {
                let debt = abs(base)
                return [
                    (String(localized: "全额 \(formatCompact(debt))"), debt),
                    ("¥1,000", 1000),
                    ("¥2,000", 2000)
                ]
            }
        }
        return [
            ("¥500", 500),
            ("¥1,000", 1000),
            ("¥5,000", 5000)
        ]
    }

    private func keypadDigit(_ text: String) -> some View {
        Button {
            pressKey(.character(text))
        } label: {
            Text(text)
                .font(.system(size: 20, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(Color.holoToolText)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.holoToolSurface)
                )
        }
        .buttonStyle(.plain)
    }

    private func keypadFn(title: String? = nil, systemImage: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 16, weight: .medium))
                } else if let title {
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                }
            }
            .foregroundStyle(Color.holoToolTextSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.holoToolBorder.opacity(0.45))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 底部选卡抽屉

    private func accountPickerSheet(for side: AccountPickerSide) -> some View {
        let selectedId = side == .from ? fromAccountId : toAccountId
        return NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    let renderableAccounts = accounts.renderable
                    ForEach(renderableAccounts, id: \.id) { account in
                        let bal = balancesByAccountId[account.id] ?? 0
                        let balText = account.accountType.isCreditCard && bal < 0
                            ? String(localized: "待还 \(formatCurrency(abs(bal)))")
                            : formatCurrency(bal)

                        Button {
                            selectAccount(account.id, for: side)
                            pickerSide = nil
                        } label: {
                            HStack(spacing: 12) {
                                Circle()
                                    .fill(AccountCardPalette.palette(for: account).accent)
                                    .frame(width: 9, height: 9)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.name)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(Color.holoToolText)
                                    Text(account.accountType.displayName)
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.holoToolTextSecondary)
                                }

                                Spacer()

                                Text(balText)
                                    .font(.system(size: 14))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.holoToolTextSecondary)

                                if account.id == selectedId {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color.holoToolAction)
                                }
                            }
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if account.id != accounts.last?.id {
                            HoloHairlineDivider()
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 8)
            }
            .background(Color.holoToolBackground.ignoresSafeArea())
            .navigationTitle(side == .from ? String(localized: "选择转出账户") : String(localized: "选择转入账户"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（只需关闭，选中即收起）
            .holoMacSheetHeader(
                side == .from ? String(localized: "选择转出账户") : String(localized: "选择转入账户"),
                onClose: { pickerSide = nil }
            )
            #endif
        }
    }

    // MARK: - 交互逻辑

    private enum KeyInput {
        case character(String)
        case backspace
        case clear
    }

    private func pressKey(_ input: KeyInput) {
        triggerLightHaptic()
        var current = (activeField == .amount) ? amountText : feeText

        switch input {
        case .clear:
            current = ""
        case .backspace:
            if !current.isEmpty { current.removeLast() }
        case .character(let ch):
            if ch == "." {
                if current.contains(".") { return }
                current = current.isEmpty ? "0." : (current + ".")
            } else {
                if current == "0" {
                    current = ch
                } else {
                    if let dotIndex = current.firstIndex(of: ".") {
                        let decimals = current.distance(from: current.index(after: dotIndex), to: current.endIndex)
                        if decimals >= 2 { return }
                    }
                    if current.count >= 10 { return }
                    current.append(ch)
                }
            }
        }

        if activeField == .amount {
            amountText = current
        } else {
            feeText = current
        }
    }

    private func togglePointOnePercentFee() {
        triggerLightHaptic()
        if parsedFee > 0 {
            feeText = ""
            return
        }
        guard parsedAmount > 0 else { return }
        let raw = NSDecimalNumber(decimal: parsedAmount).doubleValue * 0.001
        let rounded = max(0.1, (raw * 100).rounded() / 100)
        feeText = String(format: "%.2f", rounded)
    }

    private func swapAccounts() {
        triggerLightHaptic()
        let oldFrom = fromAccountId
        fromAccountId = toAccountId
        toAccountId = oldFrom
    }

    private func selectAccount(_ id: UUID, for side: AccountPickerSide) {
        switch side {
        case .from:
            if id == toAccountId {
                toAccountId = fromAccountId
            }
            fromAccountId = id
        case .to:
            if id == fromAccountId {
                fromAccountId = toAccountId
            }
            toAccountId = id
        }
    }

    private func handleCloseTap() {
        if hasUnsavedChanges {
            showDiscardConfirm = true
        } else {
            dismiss()
        }
    }

    private func loadAccountsAndPrefill() {
        let repo = FinanceRepository.shared
        let fetched = repo.getAccounts(includeArchived: false)
        accounts = fetched

        var map: [UUID: Decimal] = [:]
        for acct in fetched {
            map[acct.id] = repo.getAccountBalance(acct)
        }
        balancesByAccountId = map

        if let editing = request.editingRecord {
            fromAccountId = editing.fromAccount.renderable?.id ?? fetched.first?.id
            toAccountId = editing.toAccount.renderable?.id ?? fetched.dropFirst().first?.id
            amountText = formatPlainDecimal(editing.amount)
            feeText = editing.fee > 0 ? formatPlainDecimal(editing.fee) : ""
            date = editing.date
            note = editing.note ?? ""
        } else {
            // 智能默认配对：若预设了转入卡（如信用卡去还款），优先选非该卡的储蓄卡/余额卡作转出卡
            if let presetTo = request.presetToAccount {
                toAccountId = presetTo.id
                if let presetFrom = request.presetFromAccount, presetFrom.id != presetTo.id {
                    fromAccountId = presetFrom.id
                } else {
                    let candidate = fetched.first(where: { $0.id != presetTo.id && !$0.accountType.isCreditCard })
                        ?? fetched.first(where: { $0.id != presetTo.id })
                    fromAccountId = candidate?.id
                }
            } else if let presetFrom = request.presetFromAccount {
                fromAccountId = presetFrom.id
                toAccountId = fetched.first(where: { $0.id != presetFrom.id })?.id
            } else {
                fromAccountId = fetched.first?.id
                toAccountId = fetched.dropFirst().first?.id
            }

            if let presetAmount = request.presetAmount, presetAmount > 0 {
                amountText = formatPlainDecimal(presetAmount)
            }
            if let presetNote = request.presetNote {
                note = presetNote
            }
        }

        initialSignature = currentSignature
    }

    private func saveTransfer() {
        guard canSave, let from = fromAccount, let to = toAccount else { return }
        isSaving = true
        do {
            if let editing = request.editingRecord {
                try FinanceRepository.shared.updateTransfer(
                    groupId: editing.groupId,
                    from: from,
                    to: to,
                    amount: parsedAmount,
                    fee: parsedFee,
                    date: date,
                    note: note
                )
            } else {
                try FinanceRepository.shared.createTransfer(
                    from: from,
                    to: to,
                    amount: parsedAmount,
                    fee: parsedFee,
                    date: date,
                    note: note
                )
            }
            isSaving = false
            onComplete()
            dismiss()
        } catch {
            isSaving = false
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    // MARK: - 格式化辅助

    private func formattedEntryDate(_ value: Date) -> String {
        let cal = Calendar.current
        let month = cal.component(.month, from: value)
        let day = cal.component(.day, from: value)
        if cal.isDateInToday(value) {
            return String(localized: "今天 · \(month)月\(day)日")
        }
        if cal.isDateInYesterday(value) {
            return String(localized: "昨天 · \(month)月\(day)日")
        }
        let year = cal.component(.year, from: value)
        let currentYear = cal.component(.year, from: Date())
        if year == currentYear {
            return String(localized: "\(month)月\(day)日")
        }
        return String(localized: "\(year)年\(month)月\(day)日")
    }

    private func formatCurrency(_ value: Decimal) -> String {
        NumberFormatter.currency.string(from: NSDecimalNumber(decimal: value)) ?? "¥0.00"
    }

    private func formatCompact(_ value: Decimal) -> String {
        let doubleVal = NSDecimalNumber(decimal: value).doubleValue
        if abs(doubleVal.truncatingRemainder(dividingBy: 1)) < 0.005 {
            return String(format: "¥%.0f", doubleVal)
        }
        return String(format: "¥%.2f", doubleVal)
    }

    private func formatPlainDecimal(_ value: Decimal) -> String {
        let num = NSDecimalNumber(decimal: value)
        let rounded = num.rounding(accordingToBehavior: nil)
        if rounded == num {
            return String(format: "%.0f", num.doubleValue)
        }
        return String(format: "%.2f", num.doubleValue)
    }

    private func triggerLightHaptic() {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
}

// MARK: - 转账明细查看页（时分秒只在明细页展示）

struct AccountTransferDetailSheet: View {
    let groupId: UUID
    let onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var record: FinanceRepository.TransferRecord?
    @State private var showEditSheet: Bool = false
    @State private var showDeleteConfirm: Bool = false
    @State private var errorMessage: String?
    @State private var showError: Bool = false

    private static let detailDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        NavigationStack {
            ZStack {
                Color.holoToolBackground.ignoresSafeArea()

                if let record {
                    VStack(spacing: 0) {
                        ScrollView(showsIndicators: false) {
                            VStack(spacing: 0) {
                                heroHeader(record)
                                detailRows(record)
                            }
                            .padding(.horizontal, 24)
                        }

                        actionFooter(record)
                    }
                } else {
                    VStack(spacing: 10) {
                        Text(String(localized: "未找到该笔转账"))
                            .font(.system(size: 15))
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                }
            }
            .navigationTitle(String(localized: "转账明细"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（「关闭」由 ✕ / Esc 承担）
            .holoMacSheetHeader(String(localized: "转账明细"))
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "关闭")) {
                        dismiss()
                    }
                }
            }
            #endif
            .onAppear {
                reload()
            }
            .sheet(isPresented: $showEditSheet) {
                if let record {
                    AccountTransferSheet(
                        request: AccountTransferLaunchRequest(editingRecord: record),
                        onComplete: {
                            reload()
                            onChanged()
                        }
                    )
                    .holoSheetWidth(.form)
                }
            }
            .holoBottomConfirm(
                isPresented: $showDeleteConfirm,
                title: String(localized: "删除这笔转账？"),
                message: String(localized: "将同时恢复双方账户余额，并一并移除关联手续费（30 天内可在回收站恢复）。"),
                confirmTitle: String(localized: "删除转账"),
                presentation: .overlay
            ) {
                performDelete()
            }
            .alert(String(localized: "操作失败"), isPresented: $showError) {
                Button(String(localized: "确定"), role: .cancel) {}
            } message: {
                Text(errorMessage ?? String(localized: "请稍后重试"))
            }
        }
    }

    private func heroHeader(_ record: FinanceRepository.TransferRecord) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                if let from = record.fromAccount {
                    Circle()
                        .fill(AccountCardPalette.palette(for: from).accent)
                        .frame(width: 7, height: 7)
                }
                Text(record.fromAccount?.name ?? String(localized: "转出账户"))
                    .font(.system(size: 13, weight: .medium))
                Image(systemName: "arrow.right")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.holoToolTextSecondary)
                if let to = record.toAccount {
                    Circle()
                        .fill(AccountCardPalette.palette(for: to).accent)
                        .frame(width: 7, height: 7)
                }
                Text(record.toAccount?.name ?? String(localized: "转入账户"))
                    .font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(Color.holoToolText)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.holoToolInset))

            Text(formatCurrency(record.amount))
                .font(.system(size: 38, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.holoInfo)

            Text(String(localized: "账户间转账 · 不计入月度收支"))
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .overlay(alignment: .bottom) {
            HoloHairlineDivider()
        }
    }

    private func detailRows(_ record: FinanceRepository.TransferRecord) -> some View {
        let totalOut = record.amount + record.fee
        return VStack(spacing: 0) {
            kvRow(
                label: String(localized: "转出账户"),
                value: "\(record.fromAccount?.name ?? "—")（−\(formatCurrency(totalOut))）"
            )
            kvRow(
                label: String(localized: "转入账户"),
                value: "\(record.toAccount?.name ?? "—")（+\(formatCurrency(record.amount))）"
            )
            kvRow(
                label: String(localized: "手续费"),
                value: record.fee > 0
                    ? String(localized: "\(formatCurrency(record.fee))（已计入财务费用）")
                    : String(localized: "无")
            )
            kvRow(
                label: String(localized: "记录时间"),
                value: Self.detailDateFormatter.string(from: record.date)
            )
            kvRow(
                label: String(localized: "备注"),
                value: (record.note?.isEmpty == false) ? (record.note ?? "—") : "—",
                isLast: true
            )
        }
    }

    private func kvRow(label: String, value: String, isLast: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                Text(value)
                    .font(.system(size: 14, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolText)
                    .multilineTextAlignment(.trailing)
            }
            .padding(.vertical, 14)

            if !isLast {
                HoloHairlineDivider()
            }
        }
    }

    private func actionFooter(_ record: FinanceRepository.TransferRecord) -> some View {
        HStack(spacing: 12) {
            Button {
                showEditSheet = true
            } label: {
                Text(String(localized: "编辑转账"))
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(Color.holoToolText)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.holoToolBorder, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)

            Button {
                showDeleteConfirm = true
            } label: {
                Text(String(localized: "删除"))
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(Color.holoToolError)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.holoToolError.opacity(0.45), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 20)
        .overlay(alignment: .top) {
            HoloHairlineDivider()
        }
    }

    private func reload() {
        record = FinanceRepository.shared.fetchTransferRecord(groupId: groupId)
    }

    private func performDelete() {
        do {
            try FinanceRepository.shared.deleteTransfer(groupId: groupId)
            onChanged()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func formatCurrency(_ value: Decimal) -> String {
        NumberFormatter.currency.string(from: NSDecimalNumber(decimal: value)) ?? "¥0.00"
    }
}
