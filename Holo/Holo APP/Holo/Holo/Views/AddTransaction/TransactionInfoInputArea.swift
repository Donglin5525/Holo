//
//  TransactionInfoInputArea.swift
//  Holo
//
//  AddTransactionSheet 信息输入区 — 列表式行（账户/日期/分期）+ 备注大文本框
//

import SwiftUI
import CoreData

// MARK: - 分期金额口径

/// 分期金额框的口径。预览与保存共用这一份算法，两边不许各算各的：
/// - 新建、普通账单转分期：金额框填的是「总额」，每期 = 总额 ÷ 期数；
/// - 编辑已有分期：金额框回填的是「这一期的实付额」（TransactionStateManager.populateFromTransaction），
///   也就是每期，总额 = 每期 × 期数。
///
/// 此前预览恒按「总额」语义算，保存却按「每期 × 期数」落库：12 期 × 500 的分期改成 18 期，
/// 预览写每期 27.78，实际存成每期 500、总价 9000（2026-12-22 全局审计 H-013）。
nonisolated enum InstallmentAmountSemantics {

    struct Breakdown: Equatable {
        /// 每期实付 = 每期本金 + 每期手续费
        let paidPerPeriod: Decimal
        /// 总手续费
        let totalFee: Decimal
        /// 实际总支出
        let totalPaid: Decimal
        /// 分期本金总额（仓库接口的 `totalAmount` 参数收的就是它）
        let totalBase: Decimal
    }

    /// - Parameters:
    ///   - amountInBox: 金额框里的数
    ///   - isEditingInstallment: 是否正在编辑一笔已有分期
    static func breakdown(
        amountInBox: Decimal,
        feePerPeriod: Decimal,
        periods: Int,
        isEditingInstallment: Bool
    ) -> Breakdown {
        let count = Decimal(max(periods, 1))
        let basePerPeriod = isEditingInstallment ? amountInBox : amountInBox / count
        let totalBase = isEditingInstallment ? amountInBox * count : amountInBox
        let totalFee = feePerPeriod * count
        return Breakdown(
            paidPerPeriod: basePerPeriod + feePerPeriod,
            totalFee: totalFee,
            totalPaid: totalBase + totalFee,
            totalBase: totalBase
        )
    }
}

// MARK: - 信息输入区

extension AddTransactionSheet {

    /// 信息输入区（V3：弹窗式选择 + 固定备注框）
    var infoInputArea: some View {
        VStack(spacing: 0) {
            // 账户行（点击弹窗选择）
            accountRow

            HoloHairlineDivider()

            // 票根行（空态=添加入口；有票=N 张 · 再贴；满 3 张=禁用提示。
            // 贴上后信息卡上方出现出票舞台，此行转为再贴入口）
            receiptRow

            HoloHairlineDivider()

            // 项目行（收支都可挂靠；点击弹窗选择挂靠的财务项目）
            financeProjectRow

            HoloHairlineDivider()

            // 标签行（对象与普通标签统一入口）
            financeTagRow

            HoloHairlineDivider()

            // 日期行（点击弹窗选择）
            dateRow

            // 分期设置（点击弹窗）
            HoloHairlineDivider()
            installmentRow

            HoloHairlineDivider()

            // 补充备注（始终可见的大文本框）
            remarkSection
        }
    }

    // MARK: - 账户选择行

    /// 账户选择行（点击弹窗）
    private var accountRow: some View {
        Button {
            showNumericKeypad = false
            withAnimation(HoloAnimation.enter) {
                showAccountPicker = true
            }
        } label: {
            HStack(spacing: 12) {

                Text("账户")
                    .font(.system(size: 15))
                    .foregroundColor(.holoTextSecondary)

                Spacer()

                HStack(spacing: 4) {
                    Text(selectedAccount?.name ?? String(localized: "默认账户"))
                        .font(.system(size: 15))
                        .foregroundColor(.holoTextPrimary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.holoTextSecondary.opacity(0.5))
                }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 票根行

    /// 票根行：唯一常驻入口（点击弹来源选择覆盖弹窗）。满 3 张时点击给 toast 提示撕掉通道
    private var receiptRow: some View {
        Button {
            showNumericKeypad = false
            if receiptItems.count >= Transaction.maxReceiptCount {
                HoloToastCenter.shared.show(
                    String(localized: "已贴满 \(Transaction.maxReceiptCount) 张 · 长按票根可撕掉"),
                    type: .info
                )
                return
            }
            withAnimation(HoloAnimation.enter) {
                showReceiptSourcePicker = true
            }
        } label: {
            HStack(spacing: 12) {

                Text("票根")
                    .font(.system(size: 15))
                    .foregroundColor(.holoTextSecondary)

                Spacer()

                HStack(spacing: 4) {
                    Text(receiptRowValue)
                        .font(.system(size: 15))
                        .foregroundColor(
                            receiptItems.count >= Transaction.maxReceiptCount
                                ? .holoTextSecondary.opacity(0.5)
                                : .holoTextPrimary
                        )
                    if receiptItems.count < Transaction.maxReceiptCount {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.holoTextSecondary.opacity(0.5))
                    }
                }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("transactionSheet.receiptRow")
    }

    // MARK: - 项目选择行

    /// 财务项目选择行（点击弹窗；仅支出类型显示）
    private var financeProjectRow: some View {
        Button {
            showNumericKeypad = false
            withAnimation(HoloAnimation.enter) {
                showProjectPicker = true
            }
        } label: {
            HStack(spacing: 12) {

                Text("项目")
                    .font(.system(size: 15))
                    .foregroundColor(.holoTextSecondary)

                Spacer()

                HStack(spacing: 4) {
                    Text(selectedProject?.name ?? String(localized: "不挂项目"))
                        .font(.system(size: 15))
                        .foregroundColor(selectedProject != nil ? .holoTextPrimary : .holoTextSecondary.opacity(0.5))
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.holoTextSecondary.opacity(0.5))
                }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("transactionSheet.projectRow")
    }

    // MARK: - 标签选择行

    private var financeTagRow: some View {
        Button {
            showNumericKeypad = false
            isNoteFocused = false
            isRemarkFocused = false
            showTagPicker = true
        } label: {
            HStack(spacing: 12) {
                Text("标签")
                    .font(.system(size: 15))
                    .foregroundColor(.holoTextSecondary)

                Spacer()

                HStack(spacing: 5) {
                    if selectedTags.isEmpty {
                        Text("无")
                            .font(.system(size: 15))
                            .foregroundColor(.holoTextSecondary.opacity(0.5))
                    } else {
                        let visible = Array(selectedTags.prefix(3))
                        ForEach(visible, id: \.self) { name in
                            FinanceTagChip(
                                title: name,
                                isObject: FinanceTagRepository.shared.isObjectTagName(name),
                                isSelected: true,
                                compact: true
                            )
                        }
                        if selectedTags.count > 3 {
                            Text("+\(selectedTags.count - 3)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.holoTextSecondary)
                        }
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.holoTextSecondary.opacity(0.5))
                }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("transactionSheet.tagRow")
    }

    // MARK: - 日期选择行

    /// 日期选择行（点击弹窗）
    private var dateRow: some View {
        Button {
            showNumericKeypad = false
            withAnimation(HoloAnimation.enter) {
                showDatePicker = true
            }
        } label: {
            HStack(spacing: 12) {

                Text("日期")
                    .font(.system(size: 15))
                    .foregroundColor(.holoTextSecondary)

                Spacer()

                HStack(spacing: 4) {
                    Text(formattedSelectedDate)
                        .font(.system(size: 15))
                        .foregroundColor(.holoTextPrimary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.holoTextSecondary.opacity(0.5))
                }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 分期设置行

    /// 分期设置行（点击弹窗）。任何用户都能打开：已有分期随时可查看/修改，
    /// 「创建新分期」的门禁在弹窗里的「启用分期」开关上
    private var installmentRow: some View {
        Button {
            showNumericKeypad = false
            existingInstallmentGroups = InstallmentAccessPolicy.currentGroups()
            withAnimation(HoloAnimation.enter) {
                showInstallmentSheet = true
            }
        } label: {
            HStack(spacing: 12) {

                Text("分期")
                    .font(.system(size: 15))
                    .foregroundColor(.holoTextSecondary)

                Spacer()

                HStack(spacing: 4) {
                    if isInstallment {
                        Text("\(installmentPeriods)期")
                            .font(.system(size: 15))
                            .foregroundColor(.holoTextPrimary)
                    } else {
                        Text("未设置")
                            .font(.system(size: 15))
                            .foregroundColor(.holoTextSecondary.opacity(0.5))
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.holoTextSecondary.opacity(0.5))
                }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 备注大文本框

    /// 补充备注（始终可见的大文本框）
    private var remarkSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("备注")
                    .font(.system(size: 15))
                    .foregroundColor(.holoTextSecondary)

                Spacer()
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $remark)
                    .font(.system(size: 15))
                    .focused($isRemarkFocused)
                    .frame(minHeight: 64)
                    .scrollContentBackground(.hidden)
                    .padding(.leading, -5)

                if remark.isEmpty {
                    Text("添加补充备注（可选）…")
                        .font(.system(size: 15))
                        .foregroundColor(.holoTextSecondary.opacity(0.5))
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
        }
        .padding(.vertical, 12)
    }

    // MARK: - 分期详情设置（弹窗中使用）

    /// 分期详情设置
    var installmentDetailSection: some View {
        VStack(spacing: HoloSpacing.md) {
            // 期数快捷选择
            VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                Text("期数")
                    .font(.holoCaption)
                    .foregroundColor(.holoTextSecondary)

                HStack(spacing: HoloSpacing.sm) {
                    ForEach([3, 6, 12, 24], id: \.self) { period in
                        Button {
                            installmentPeriods = period
                            showCustomPeriods = false
                        } label: {
                            Text("\(period)期")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(
                                    !showCustomPeriods && installmentPeriods == period
                                        ? .white : .holoTextPrimary
                                )
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    !showCustomPeriods && installmentPeriods == period
                                        ? Color.holoPrimary : Color.holoBackground
                                )
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        showCustomPeriods = true
                    } label: {
                        if showCustomPeriods {
                            HStack(spacing: 2) {
                                TextField("", text: $customPeriodsText)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(.white)
                                    #if canImport(UIKit)
                                    .keyboardType(.numberPad)
                                    #else
                                    // macOS：无数字键盘类型
                                    #endif
                                    .frame(width: 30)
                                    .multilineTextAlignment(.center)
                                    .onChange(of: customPeriodsText) { _, newValue in
                                        // 分期定义就是≥2期（与仓储守卫一致）：
                                        // 敲1期会在转分期「先删后建」时删掉原交易再创建失败，造成数据丢失
                                        if let val = Int(newValue), val >= 2 {
                                            installmentPeriods = val
                                        }
                                    }
                                Text("期")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(.white)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.holoPrimary)
                            .clipShape(Capsule())
                        } else {
                            Text("自定义")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(.holoTextSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.holoBackground)
                                .clipShape(Capsule())
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            // 每期手续费
            HStack(spacing: HoloSpacing.sm) {
                Text("手续费")
                    .font(.holoCaption)
                    .foregroundColor(.holoTextSecondary)

                HStack(spacing: 4) {
                    Text("¥")
                        .font(.holoBody)
                        .foregroundColor(.holoTextSecondary)
                    TextField("0.00", text: $feePerPeriod)
                        .font(.holoBody)
                        #if canImport(UIKit)
                        .keyboardType(.decimalPad)
                        #endif
                        .frame(width: 80)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.holoBackground)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))

                Text("/每期")
                    .font(.holoCaption)
                    .foregroundColor(.holoTextSecondary)

                Spacer()
            }

            Divider()

            // 实时计算预览
            installmentPreview
        }
        .padding(.horizontal, 16)
        .padding(.bottom, HoloSpacing.md)
    }

    /// 分期预览信息。金额框在编辑已有分期时是「每期」、其余情况是「总额」，口径见 InstallmentAmountSemantics
    private var installmentPreview: some View {
        let breakdown = InstallmentAmountSemantics.breakdown(
            amountInBox: Decimal(string: displayAmountString) ?? 0,
            feePerPeriod: Decimal(string: feePerPeriod) ?? 0,
            periods: installmentPeriods,
            isEditingInstallment: editingTransaction?.isInstallment == true
        )

        return VStack(spacing: HoloSpacing.xs) {
            installmentPreviewRow(label: String(localized: "每期金额"), value: formatPreviewAmount(breakdown.paidPerPeriod))
            installmentPreviewRow(label: String(localized: "总手续费"), value: formatPreviewAmount(breakdown.totalFee))
            installmentPreviewRow(label: String(localized: "实际总支出"), value: formatPreviewAmount(breakdown.totalPaid))
        }
    }

    private func installmentPreviewRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
            Spacer()
            Text(value)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.holoTextPrimary)
        }
    }

    private func formatPreviewAmount(_ amount: Decimal) -> String {
        let formatter = NumberFormatter.currency
        return formatter.string(from: amount as NSDecimalNumber) ?? "¥0.00"
    }

    /// 格式化的日期显示文字。编辑模式在日期后追加发生时刻到秒（发生时间只在明细页可见，列表不带）；
    /// 新建模式不显示——交易尚未发生，且避免暗示时分可改（日期弹层只暴露日期组件）
    private var formattedSelectedDate: String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMdEEEE")
        let text = f.string(from: selectedDate)
        if isEditMode {
            let t = DateFormatter()
            t.locale = Locale(identifier: "zh_CN")
            t.dateFormat = "HH:mm:ss"
            let time = t.string(from: selectedDate)
            if selectedDate.isToday { return String(localized: "\(text)（今天）") + " " + time }
            return "\(text) \(time)"
        }
        if selectedDate.isToday { return String(localized: "\(text)（今天）") }
        return text
    }

    // MARK: - 弹窗视图

    /// 账户选择弹窗
    var accountPopup: some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(HoloAnimation.enter) {
                        showAccountPicker = false
                    }
                }

            VStack(spacing: 0) {
                Text("选择账户")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.holoTextPrimary)
                    .padding(.top, 20)
                    .padding(.bottom, 12)

                ScrollView(showsIndicators: false) {
                    ForEach(accounts, id: \.objectID) { account in
                        Button {
                            selectedAccount = account
                            lastSelectedAccountId = account.id.uuidString
                            withAnimation(HoloAnimation.enter) {
                                showAccountPicker = false
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: account.icon)
                                    .font(.system(size: 16))
                                    .foregroundColor(account.swiftUIColor)
                                    .frame(width: 24)

                                Text(account.name)
                                    .font(.system(size: 15))
                                    .foregroundColor(.holoTextPrimary)

                                Spacer()

                                if selectedAccount?.objectID == account.objectID {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.holoPrimary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxHeight: 280)

                Divider()

                Button("取消") {
                    withAnimation(HoloAnimation.enter) {
                        showAccountPicker = false
                    }
                }
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.holoTextSecondary)
                .padding(.vertical, 14)
            }
            .frame(maxWidth: 320)
            .background(Color.holoCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
            .shadow(color: .black.opacity(0.15), radius: 20, y: 10)
        }
        .transition(.opacity)
    }

    /// 项目选择弹窗
    var projectPopup: some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(HoloAnimation.enter) {
                        showProjectPicker = false
                    }
                }

            VStack(spacing: 0) {
                Text("挂到哪个项目")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.holoTextPrimary)
                    .padding(.top, 20)
                    .padding(.bottom, 12)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        // 不挂项目（记忆只在支出域生效——收入挂项目低频，误挂比漏挂伤害大）
                        Button {
                            selectedProject = nil
                            if transactionType == .expense {
                                lastSelectedFinanceProjectId = nil
                            }
                            withAnimation(HoloAnimation.enter) {
                                showProjectPicker = false
                            }
                        } label: {
                            HStack {
                                Text("不挂项目")
                                    .font(.system(size: 15))
                                    .foregroundColor(.holoTextSecondary)
                                Spacer()
                                if selectedProject == nil {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.holoPrimary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        ForEach(financeProjects, id: \.objectID) { project in
                            Divider()
                                .padding(.leading, 16)

                            Button {
                                selectedProject = project
                                if transactionType == .expense {
                                    lastSelectedFinanceProjectId = project.id.uuidString
                                }
                                withAnimation(HoloAnimation.enter) {
                                    showProjectPicker = false
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Text(project.icon)
                                        .font(.system(size: 16))
                                        .frame(width: 24)

                                    Text(project.name)
                                        .font(.system(size: 15))
                                        .foregroundColor(.holoTextPrimary)
                                        .lineLimit(1)

                                    Spacer()

                                    if selectedProject?.objectID == project.objectID {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundColor(.holoPrimary)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("projectPopup.option.\(project.name)")
                        }
                    }
                }
                .frame(maxHeight: 280)

                Divider()

                Button("取消") {
                    withAnimation(HoloAnimation.enter) {
                        showProjectPicker = false
                    }
                }
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.holoTextSecondary)
                .padding(.vertical, 14)
            }
            .frame(maxWidth: 320)
            .background(Color.holoCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
            .shadow(color: .black.opacity(0.15), radius: 20, y: 10)
        }
        .transition(.opacity)
    }

    /// 日期选择弹窗
    var datePopup: some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(HoloAnimation.enter) {
                        showDatePicker = false
                    }
                }

            VStack(spacing: 0) {
                Text("选择日期")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.holoTextPrimary)
                    .padding(.top, 20)
                    .padding(.bottom, 8)

                DatePicker(
                    "",
                    selection: $selectedDate,
                    displayedComponents: [.date]
                )
                .datePickerStyle(.graphical)
                .environment(\.locale, SeedLanguage.current.displayLocale)
                .padding(.horizontal, 16)

                Divider()

                Button("完成") {
                    withAnimation(HoloAnimation.enter) {
                        showDatePicker = false
                    }
                }
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.holoPrimary)
                .padding(.vertical, 14)
            }
            .frame(maxWidth: 340)
            .background(Color.holoCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
            .shadow(color: .black.opacity(0.15), radius: 20, y: 10)
        }
        .transition(.opacity)
    }

    /// 分期设置弹窗
    var installmentPopup: some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(HoloAnimation.enter) {
                        showInstallmentSheet = false
                    }
                }

            VStack(spacing: 0) {
                Text("分期设置")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.holoTextPrimary)
                    .padding(.top, 20)
                    .padding(.bottom, 8)

                // 高度随内容走：放得下就直接排（开关关着时只剩标题、开关、免费版小字、完成），
                // 小屏或大字号放不下才退回可滚动（沿用原 400 上限），不截断
                ViewThatFits(in: .vertical) {
                    installmentPopupContent

                    ScrollView(showsIndicators: false) {
                        installmentPopupContent
                    }
                    .frame(maxHeight: 400)
                }

                Divider()

                Button("完成") {
                    withAnimation(HoloAnimation.enter) {
                        showInstallmentSheet = false
                    }
                }
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.holoPrimary)
                .padding(.vertical, 14)
            }
            .onChange(of: isInstallment) { _, enabled in
                gateInstallmentToggle(enabled)
            }
            .frame(maxWidth: 340)
            .background(Color.holoCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
            .shadow(color: .black.opacity(0.15), radius: 20, y: 10)
        }
        .transition(.opacity)
        .holoQuotaNotice(notice: $installmentOneAtATimeNotice) {
            requestPlusForInstallment()
        }
    }

    /// 分期设置弹窗的内容区：「启用分期」开关 + （打开时）期数/手续费/金额 + 免费版名额小字。
    /// ViewThatFits 的两个分支共用，门禁的 onChange 挂在弹窗外框上，只有一份。
    private var installmentPopupContent: some View {
        VStack(spacing: 0) {
            Toggle(isOn: $isInstallment) {
                Text("启用分期")
                    .font(.system(size: 15, weight: .medium))
            }
            .padding(.horizontal, 16)

            if isInstallment {
                installmentDetailSection
            }

            if !entitlementState.isPlusActive {
                installmentFreeTierFootnote
            }
        }
    }

    // MARK: - 启用分期开关（创建新分期的门禁）

    /// 「启用分期」开关拨到「开」时：会创建新分期组的，先过分期准入——
    /// 名额已满 → 弹回关闭并弹付费墙，购买成功后自动打开；被「一次一个」挡住 → 弹回关闭并出说明卡。
    /// 编辑已有分期时，开关只是在「保留 / 取消分期」之间切换（保存走原组就地更新，不创建新组），不设门禁。
    private func gateInstallmentToggle(_ enabled: Bool) {
        let editsExistingInstallment = editingTransaction?.isInstallment == true
        guard enabled, !editsExistingInstallment else { return }

        // 冷启动空窗期：内存里的「免费」可能只是磁盘上的旧快照。先弹回关闭，等权益刷新落定（或到点）再判，
        // 通过才打开——等待期间开关是关的，不会被当成「已启用分期」存下去
        if !entitlementState.hasSettledStatus && !installmentGateHasWaitedForEntitlement {
            isInstallment = false
            Task { @MainActor in
                await HoloPlusActionCoordinator.shared.waitForSettledEntitlement()
                installmentGateHasWaitedForEntitlement = true
                // 等待期间用户已关掉分期弹窗 = 放弃这次打开，不再补判
                guard showInstallmentSheet else { return }
                applyInstallmentAccessDecision()
            }
            return
        }
        applyInstallmentAccessDecision()
    }

    /// 按准入结果处置开关：允许 → 打开（已打开则不变）；被挡 → 弹回关闭并给出对应出路
    private func applyInstallmentAccessDecision() {
        switch InstallmentAccessPolicy.evaluate(
            isPlusActive: entitlementState.isPlusActive,
            groups: InstallmentAccessPolicy.currentGroups()
        ) {
        case .allowed:
            isInstallment = true
        case .blockedByActiveInstallment(let occupying):
            isInstallment = false
            // 占位分期的称呼：备注优先，没填备注用每期金额
            let amount = NumberFormatter.currency.string(from: NSDecimalNumber(decimal: occupying.perPeriodAmount)) ?? ""
            installmentOneAtATimeNotice = .installmentOneAtATime(
                name: occupying.note ?? amount,
                remainingPeriods: occupying.remainingPeriods
            )
        case .blockedByQuota:
            isInstallment = false
            requestPlusForInstallment()
        }
    }

    /// 分期名额已满 → 付费墙；购买成功后「启用分期」开关自动打开（直接关闭 = 维持关闭）
    private func requestPlusForInstallment() {
        let isInstallmentBinding = $isInstallment
        HoloPlusActionCoordinator.shared.requirePlus(
            context: .financeInstallment,
            resume: { isInstallmentBinding.wrappedValue = true }
        )
    }

    /// 免费版规则与已用名额小字（Plus 不显示）
    private var installmentFreeTierFootnote: some View {
        Text("免费版最多 3 个分期，一次进行一个 · 已用 \(existingInstallmentGroups.count)/3")
            .font(.system(size: 12))
            .foregroundColor(.holoTextSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 12)
    }
}
