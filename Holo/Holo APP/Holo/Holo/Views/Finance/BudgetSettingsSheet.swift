//
//  BudgetSettingsSheet.swift
//  Holo
//
//  预算设置 Sheet - 新建/编辑账户预算（总预算 + 分类预算）
//
//  2026-12-13 接入统一底座（页面风格统一样板间，原型：
//  docs/design/2026-12-13-页面风格统一原型/index.html 第 01 节）：
//  HoloSheetScaffold 外壳 + 贴底唯一主按钮 + 纸面行件 + 记一笔同款计算键盘（HoloAmountKeypad）。
//  功能、字段与保存逻辑和改版前一致：分类、金额、周期、起始日期。
//

import SwiftUI
import CoreData

/// 预算设置模式
enum BudgetSheetMode: String, CaseIterable {
    case total, category

    var displayName: String {
        switch self {
        case .total: return String(localized: "总预算")
        case .category: return String(localized: "分类预算")
        }
    }
}

struct BudgetSettingsSheet: View {

    let account: Account
    let existingBudget: Budget?
    let initialMode: BudgetSheetMode?
    let onComplete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var budgetSettings = FinanceBudgetSettings.shared

    @State private var mode: BudgetSheetMode = .total
    /// 计算键盘的金额串（"0" 起，可含 + − × ÷ 算式，与记一笔同口径）
    @State private var amountText: String = "0"
    @State private var selectedPeriod: BudgetPeriod = .month
    @State private var startDate: Date = Date()
    @State private var showError = false
    @State private var errorMessage = ""
    @State private var showDeleteConfirm = false
    @State private var showDiscardAlert = false
    @State private var showStartDatePicker = false
    @State private var showKeypad = false

    // 分类预算相关
    @State private var selectedCategory: Category?
    @State private var categories: [Category] = []
    @State private var expandedParentId: UUID?

    // 打开时的快照：关闭时据此判断有没有留下未保存内容（空内容直关）
    @State private var hasLoadedInitialState = false
    @State private var refilledBudgetId: NSManagedObjectID?
    @State private var initialAmount: Decimal = 0
    @State private var initialStartDate: Date = Date()
    @State private var initialPeriod: BudgetPeriod = .month

    private var isEditMode: Bool { existingBudget != nil }

    private var isCategoryMode: Bool { mode == .category }

    /// 键盘金额串求值后的预算金额（"1500-200" 这类算式按结果计）
    private var budgetAmount: Decimal {
        Decimal(string: AmountMath.resolve(amountText)) ?? 0
    }

    private var isValid: Bool {
        guard budgetAmount > 0 else { return false }
        if isCategoryMode { return selectedCategory != nil }
        return true
    }

    /// 主按钮置灰的原因，随输入即时消失
    private var disabledHint: String? {
        guard !isValid else { return nil }
        guard budgetAmount <= 0 else { return String(localized: "请选择一个分类") }
        return isEditMode ? String(localized: "填个金额才能保存") : String(localized: "填个金额就能创建")
    }

    /// 与打开时相比有没有留下有效内容（零值不算；删空、切回初始态都视为没填）
    private var hasUnsavedChanges: Bool {
        if budgetAmount != initialAmount { return true }
        if startDate != initialStartDate { return true }
        if !isEditMode {
            if selectedCategory != nil { return true }
            if selectedPeriod != initialPeriod { return true }
        }
        return false
    }

    private var strictModeBinding: Binding<Bool> {
        Binding(
            get: { account.isRenderable && budgetSettings.isEnabled(for: account.id) },
            set: { newValue in
                guard account.isRenderable else { return }
                if newValue {
                    gatePlusBudget { budgetSettings.enable(for: account.id) }
                } else {
                    budgetSettings.disable(for: account.id)
                }
            }
        )
    }

    /// 分段切换拦截：账户总预算免费开放，切到分类预算需 Plus
    private var modeBinding: Binding<BudgetSheetMode> {
        Binding(
            get: { mode },
            set: { newMode in
                if newMode == .category {
                    gatePlusBudget { mode = .category }
                } else {
                    mode = newMode
                }
            }
        )
    }

    private func gatePlusBudget(_ action: @escaping () -> Void) {
        guard HoloEntitlementState.shared.isPlusActive else {
            HoloPlusActionCoordinator.shared.requirePlus(context: .budget, resume: action)
            return
        }
        action()
    }

    private var modeSegments: [HoloSegmentItem<BudgetSheetMode>] {
        BudgetSheetMode.allCases.map { HoloSegmentItem(tag: $0, title: $0.displayName) }
    }

    private var periodSegments: [HoloSegmentItem<BudgetPeriod>] {
        BudgetPeriod.allCases.map { HoloSegmentItem(tag: $0, title: $0.displayName) }
    }

    private static let startDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()

    private var startDateText: String {
        Self.startDateFormatter.string(from: startDate)
    }

    init(
        account: Account,
        existingBudget: Budget? = nil,
        initialMode: BudgetSheetMode? = nil,
        onComplete: @escaping () -> Void
    ) {
        self.account = account
        self.existingBudget = existingBudget
        self.initialMode = initialMode
        self.onComplete = onComplete
    }

    var body: some View {
        HoloSheetScaffold(
            title: isEditMode ? String(localized: "预算设置") : String(localized: "新建预算"),
            onClose: closeSheet,
            primaryTitle: isEditMode ? String(localized: "保存") : String(localized: "创建"),
            primaryAction: { saveBudget() },
            primaryDisabled: !isValid,
            primaryHint: disabledHint
        ) {
            if showKeypad {
                keypadSummary
            } else {
                formContent
            }
        }
        // 计算键盘托盘：弹出时从底部升起，盖住底栏（与记一笔同一个键盘）
        .overlay(alignment: .bottom) {
            if showKeypad {
                keypadTray
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(HoloAnimation.resolved(HoloAnimation.quick, reduceMotion: reduceMotion), value: showKeypad)
        .sheet(isPresented: $showStartDatePicker) {
            HoloDateOptionSheet(String(localized: "起始日期"), date: $startDate)
        }
        .interactiveDismissDisabled(hasUnsavedChanges)
        .sheetDismissGuard { closeSheet() }
        .unsavedChangesAlert(isPresented: $showDiscardAlert) {
            dismiss()
        }
        .alert("操作失败", isPresented: $showError) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
        .holoBottomConfirm(
            isPresented: $showDeleteConfirm,
            title: String(localized: "确认删除"),
            message: String(localized: "确定要删除该预算吗？删除后预算追踪将停止。"),
            confirmTitle: String(localized: "删除")
        ) {
            deleteBudget()
        }
        .onAppear { loadInitialState() }
        .onChange(of: existingBudget?.objectID) { _, _ in
            refillFromExistingBudget()
            recordInitialState()
        }
        .onChange(of: mode) { _, newMode in
            // 切到总预算时清掉已选分类（与改版前一致）
            if newMode == .total {
                selectedCategory = nil
            }
        }
        .presentationDetents([.large])
    }

    // MARK: - Form

    private var formContent: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                if !isEditMode {
                    HoloBoxedSegment(items: modeSegments, selection: modeBinding)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                }

                if isCategoryMode {
                    VStack(alignment: .leading, spacing: 8) {
                        HoloSectionLabel(text: String(localized: "分类"))
                        if isEditMode {
                            readOnlyCategoryList
                        } else {
                            CategoryBudgetPicker(
                                selectedCategory: $selectedCategory,
                                categories: categories,
                                expandedParentId: $expandedParentId
                            )
                        }
                    }
                    .padding(.top, 22)
                }

                amountSection
                    .padding(.top, 22)

                VStack(alignment: .leading, spacing: 8) {
                    HoloSectionLabel(text: String(localized: "周期"))
                    if isEditMode {
                        HoloPropertyList {
                            HoloPropertyRow(
                                title: selectedPeriod.displayName,
                                value: String(localized: "创建后不可更改"),
                                showsChevron: false
                            )
                        }
                    } else {
                        HoloBoxedSegment(items: periodSegments, selection: $selectedPeriod)
                    }
                }
                .padding(.top, 22)

                HoloPropertyList {
                    HoloPropertyRow(title: String(localized: "起始日期"), value: startDateText) {
                        showStartDatePicker = true
                    }
                }
                .padding(.top, 12)

                // 严格预算模式是账户级开关，只在总预算下出现（分类预算不结转）；
                // 点了立即生效，不随「创建/保存」走，也不计入未保存判定
                if !isCategoryMode {
                    HoloPropertyList {
                        HoloPropertyRow(
                            title: String(localized: "超支结转到下月"),
                            subtitle: String(localized: "超支多少，下个月的预算额度就扣多少（最低扣到 0）；省下的钱不累积，下月不超支就自动恢复原额度。仅作用于账户总预算，分类预算不结转。"),
                            showsChevron: false
                        ) {
                            Toggle("", isOn: strictModeBinding)
                                .labelsHidden()
                                .toggleStyle(.holoPaper)
                                .accessibilityLabel(Text("超支结转到下月"))
                        }
                    }
                    .padding(.top, 12)
                }

                if isEditMode {
                    Button {
                        showDeleteConfirm = true
                    } label: {
                        Text("删除预算")
                    }
                    .buttonStyle(.holoPaperDanger)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 24)
                }
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.top, 4)
            .padding(.bottom, HoloSpacing.page)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// 金额：主角大数字。iOS 点它弹出计算键盘；macOS 没有触屏键盘，直接在输入框里打字。
    private var amountSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HoloSectionLabel(text: String(localized: "金额"))
            #if os(macOS)
            TextField("0", text: macAmountBinding)
                .textFieldStyle(.plain)
                .font(.holoEditorialSerifFixed(size: 40, bold: true))
                .foregroundStyle(budgetAmount > 0 ? Color.holoInkDeep : Color.holoTextPlaceholder)
                .monospacedDigit()
                .focused($isMacAmountFocused)
                .onSubmit { isMacAmountFocused = false }
                .accessibilityIdentifier("budget-sheet.amount")
            #else
            Button {
                withAnimation(HoloAnimation.resolved(HoloAnimation.quick, reduceMotion: reduceMotion)) {
                    showKeypad = true
                }
            } label: {
                amountDisplay
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            #endif
        }
    }

    #if os(macOS)
    /// macOS 金额输入框：只收数字和一个小数点，去掉多余的前导零（与记一笔 Mac 分支同口径）
    @FocusState private var isMacAmountFocused: Bool

    private var macAmountBinding: Binding<String> {
        Binding(
            get: { amountText },
            set: { newValue in
                let pieces = newValue
                    .filter { "0123456789.".contains($0) }
                    .split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
                var text = String(pieces.first ?? "")
                if pieces.count > 1 {
                    text += "." + pieces[1].replacingOccurrences(of: ".", with: "")
                }
                while text.count > 1 && text.hasPrefix("0") && !text.hasPrefix("0.") {
                    text.removeFirst()
                }
                amountText = text.isEmpty ? "0" : text
            }
        )
    }
    #endif

    /// 与记一笔同口径：算式输入中原样显示；否则整数 40pt 宋体 + 小数 20pt。
    /// 没输入金额时显示占位「¥ 0.00」。
    @ViewBuilder private var amountDisplay: some View {
        if AmountMath.containsOperator(amountText) {
            Text(verbatim: "¥ \(amountText)")
                .font(.holoEditorialSerifFixed(size: 30, bold: true))
                .foregroundStyle(Color.holoInkDeep)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if budgetAmount > 0, let dot = amountText.firstIndex(of: ".") {
                    Text(verbatim: "¥ \(amountText[..<dot])")
                        .font(.holoEditorialSerifFixed(size: 40, bold: true))
                        .foregroundStyle(Color.holoInkDeep)
                    Text(verbatim: String(amountText[dot...]))
                        .font(.holoEditorialSerifFixed(size: 20))
                        .foregroundStyle(Color.holoToolTextSecondary)
                } else if budgetAmount > 0 {
                    Text(verbatim: "¥ \(amountText)")
                        .font(.holoEditorialSerifFixed(size: 40, bold: true))
                        .foregroundStyle(Color.holoInkDeep)
                } else {
                    Text(verbatim: "¥ 0.00")
                        .font(.holoEditorialSerifFixed(size: 40))
                        .foregroundStyle(Color.holoTextPlaceholder)
                }
                if showKeypad {
                    Rectangle()
                        .fill(Color.holoToolAction)
                        .frame(width: 2, height: 34)
                        .holoAmbientOpacity()
                        .padding(.leading, 3)
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(budgetAmount > 0 ? "¥ \(amountText)" : String(localized: "金额")))
        }
    }

    /// 编辑态的只读分类行（创建后不可更改）
    private var readOnlyCategoryList: some View {
        HoloPropertyList {
            HStack(spacing: 10) {
                if let category = selectedCategory {
                    CategoryIconBadge(category: category, diameter: 36)
                    Text(category.name)
                        .font(.system(size: 16.5, weight: .medium))
                        .foregroundStyle(Color.holoInkDeep)
                }
                Spacer(minLength: 8)
                Text("创建后不可更改")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.holoInkSoft)
            }
            .frame(minHeight: HoloPaperMetrics.propertyRowHeight)
            .overlay(alignment: .top) { HoloHairlineDivider() }
        }
    }

    // MARK: - Keypad

    /// 键盘弹出时的上半屏：金额 + 已选内容摘要；点哪行就收起键盘回去改哪项
    private var keypadSummary: some View {
        VStack(alignment: .leading, spacing: 0) {
            amountSection
                .padding(.top, 12)

            HoloPropertyList {
                if !isEditMode && isCategoryMode {
                    HoloPropertyRow(
                        title: String(localized: "分类"),
                        value: selectedCategory?.name ?? ""
                    ) {
                        dismissKeypad()
                    }
                }
                if !isEditMode {
                    HoloPropertyRow(title: String(localized: "周期"), value: selectedPeriod.displayName) {
                        dismissKeypad()
                    }
                }
                HoloPropertyRow(title: String(localized: "起始日期"), value: startDateText) {
                    dismissKeypad()
                }
            }
            .padding(.top, 22)
        }
        .padding(.horizontal, HoloSpacing.page)
    }

    /// 计算键盘托盘：运算符顶排条 36 + 主键盘 4 行 × 46；背景延伸到底部安全区
    private var keypadTray: some View {
        VStack(spacing: 0) {
            HoloAmountOperatorRow(amountText: $amountText)

            HoloAmountKeypad(
                amountText: $amountText,
                onConfirm: {
                    // ✓：填齐了直接创建 / 保存；没齐则收起键盘，底栏会写明还差什么
                    if isValid {
                        saveBudget()
                    } else {
                        dismissKeypad()
                    }
                },
                onNext: { dismissKeypad() },
                operatorsInTray: true
            )
        }
        .background(
            Color.holoToolBackground
                .overlay(alignment: .top) { HoloHairlineDivider() }
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func dismissKeypad() {
        withAnimation(HoloAnimation.resolved(HoloAnimation.quick, reduceMotion: reduceMotion)) {
            showKeypad = false
        }
    }

    // MARK: - Lifecycle

    /// 首次打开：取分类列表、给新建态一个默认起始日期、编辑态按传入的预算回填。
    /// 从日期弹层返回会再次触发 onAppear，不能重置用户已填的内容。
    private func loadInitialState() {
        // 加载分类列表（同步 Core Data fetch）
        let request = Category.fetchRequest()
        request.predicate = NSPredicate(format: "type == %@", TransactionType.expense.rawValue)
        request.sortDescriptors = [NSSortDescriptor(key: "sortOrder", ascending: true)]
        categories = (try? CoreDataStack.shared.viewContext.fetch(request)) ?? []

        guard !hasLoadedInitialState else { return }
        hasLoadedInitialState = true

        // 设置初始模式
        if let initialMode {
            mode = initialMode
        }

        // 新建模式：默认起始日期为当前账单周期的 start
        // 使本周期已发生的消费纳入预算统计
        startDate = FinancePeriodSettings.shared.currentCycleStart

        refillFromExistingBudget()
        recordInitialState()
    }

    /// 编辑态回填，以预算对象身份为键只做一次。
    /// 调用方常在同一处先写「要编辑的预算」、再写「显示弹层」：弹层第一次出现时拿到的可能还是空值，
    /// onAppear 已经过了预算才到位。所以这里不能只在 onAppear 里读一次，
    /// 还要跟着 `existingBudget?.objectID` 的变化补做（见 body 的 onChange）。
    private func refillFromExistingBudget() {
        guard let budget = existingBudget, refilledBudgetId != budget.objectID else { return }
        refilledBudgetId = budget.objectID

        amountText = AmountMath.format(budget.amount.decimalValue)
        selectedPeriod = budget.budgetPeriod
        startDate = budget.startDate

        // 编辑分类预算时切换模式
        if budget.categoryId != nil {
            mode = .category
            selectedCategory = BudgetRepository.shared.findCategory(by: budget.categoryId)
        }
    }

    /// 记下「打开时的样子」，关闭时据此判断有没有未保存内容
    private func recordInitialState() {
        initialAmount = budgetAmount
        initialStartDate = startDate
        initialPeriod = selectedPeriod
    }

    // MARK: - Actions

    /// 关闭入口统一走这里：有未保存内容先确认，没内容直接关（空内容直关）
    private func closeSheet() {
        if hasUnsavedChanges {
            showDiscardAlert = true
        } else {
            dismiss()
        }
    }

    private func saveBudget() {
        if isCategoryMode && !HoloEntitlementState.shared.isPlusActive {
            HoloPlusActionCoordinator.shared.requirePlus(context: .budget) {
                saveBudget()
            }
            return
        }
        do {
            if let budget = existingBudget {
                try BudgetRepository.shared.updateBudget(
                    budget,
                    amount: budgetAmount,
                    startDate: startDate
                )
            } else {
                if isCategoryMode {
                    guard let category = selectedCategory else {
                        errorMessage = String(localized: "请选择一个分类")
                        showError = true
                        return
                    }
                    _ = try BudgetRepository.shared.addCategoryBudget(
                        accountId: account.id,
                        categoryId: category.id,
                        amount: budgetAmount,
                        period: selectedPeriod,
                        startDate: startDate
                    )
                } else {
                    _ = try BudgetRepository.shared.addBudget(
                        accountId: account.id,
                        amount: budgetAmount,
                        period: selectedPeriod,
                        startDate: startDate
                    )
                }
            }
            HapticManager.success()
            onComplete()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func deleteBudget() {
        guard let budget = existingBudget else { return }
        do {
            try BudgetRepository.shared.deleteBudget(budget)
            HapticManager.success()
            onComplete()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
    }
}
