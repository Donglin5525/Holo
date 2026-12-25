//
//  TransactionLineItemsDetailSheet.swift
//  Holo
//
//  购物小账明细页（一期 M3，严格落实原型画板 03）：
//  - 纸底无卡排印 + 0.5pt 暖灰细线 + 等宽数字；
//  - 标价/运费/优惠汇总 + 可展开「分摊说明」；
//  - 分类筛选条仅在拆出 ≥2 个不同分类或存在待核对项时展示，稀疏态自然留白；
//  - 点击商品行可在行内轻改规格、分类（严格只列用户账本已有活支出分类）、实付额并即时重算单位价；
//  - 底部「一键拆为独立账单」走贴底确认弹层（holoBottomConfirm），绝不用浮空 confirmationDialog。
//

import SwiftUI

struct TransactionLineItemsDetailSheet: View {
    enum LineItemSheetMode {
        case persisted(UUID)
        case draft(
            messageID: UUID,
            merchantTitle: String,
            grossAmount: Decimal,
            parentCategoryName: String?,
            dateText: String?
        )
    }

    let mode: LineItemSheetMode
    var onChanged: (() -> Void)? = nil

    init(transactionID: UUID, onChanged: (() -> Void)? = nil) {
        self.mode = .persisted(transactionID)
        self.onChanged = onChanged
    }

    init(
        draftMessageID: UUID,
        merchantTitle: String,
        grossAmount: Decimal,
        parentCategoryName: String?,
        dateText: String?,
        onChanged: (() -> Void)? = nil
    ) {
        self.mode = .draft(
            messageID: draftMessageID,
            merchantTitle: merchantTitle,
            grossAmount: grossAmount,
            parentCategoryName: parentCategoryName,
            dateText: dateText
        )
        self.onChanged = onChanged
    }

    private var isDraftMode: Bool {
        if case .draft = mode { return true }
        return false
    }

    private var modeTaskKey: String {
        switch mode {
        case .persisted(let id): return "p:\(id.uuidString)"
        case .draft(let id, _, _, _, _): return "d:\(id.uuidString)"
        }
    }

    @Environment(\.dismiss) private var dismiss

    @State private var merchantTitle: String = ""
    @State private var transactionDate: Date = Date()
    @State private var transactionGrossAmount: Decimal = 0
    @State private var accountName: String = ""
    @State private var parentCategoryName: String = ""
    @State private var parentCategoryID: UUID? = nil

    @State private var meta: TransactionReceiptMetaSnapshot? = nil
    @State private var items: [TransactionLineItemSnapshot] = []
    @State private var draftDetail: HoloVisionReceiptDetail? = nil
    @State private var draftItemIDs: [UUID] = []
    @State private var categories: [CategoryOption] = []

    @State private var selectedFilter: FilterKey = .all
    @State private var showAllocationBreakdown: Bool = false
    @State private var editingItemID: UUID? = nil
    @State private var draftSpec: String = ""
    @State private var draftCategoryID: UUID? = nil
    @State private var draftPaidText: String = ""

    @State private var showSplitConfirm: Bool = false
    @State private var errorMessage: String? = nil

    private struct CategoryOption: Identifiable, Equatable {
        let id: UUID
        let label: String
    }

    private enum FilterKey: Hashable {
        case all
        case category(UUID?)
        case needsReview
    }

    private var categoryLabelByID: [UUID: String] {
        Dictionary(categories.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
    }

    private var distinctCategoryBuckets: [(id: UUID?, label: String, total: Decimal)] {
        var totals: [UUID?: Decimal] = [:]
        for item in items {
            let validId = item.categoryId.flatMap { categoryLabelByID[$0] != nil ? $0 : nil }
            let bucketKey = validId ?? parentCategoryID
            totals[bucketKey, default: 0] += item.paidAmount
        }
        return totals
            .map { key, total in
                let label = key.flatMap { categoryLabelByID[$0] } ?? (parentCategoryName.isEmpty ? String(localized: "未分类") : parentCategoryName)
                return (id: key, label: label, total: total)
            }
            .sorted { $0.total > $1.total }
    }

    private var flaggedCount: Int {
        items.filter(\.needsReview).count
    }

    private var shouldShowFilterStrip: Bool {
        distinctCategoryBuckets.count >= 2 || flaggedCount > 0
    }

    private var filteredItems: [TransactionLineItemSnapshot] {
        switch selectedFilter {
        case .all:
            return items
        case .needsReview:
            return items.filter(\.needsReview)
        case .category(let targetId):
            return items.filter { item in
                let validId = item.categoryId.flatMap { categoryLabelByID[$0] != nil ? $0 : nil }
                return (validId ?? parentCategoryID) == targetId
            }
        }
    }

    private var itemsPaidSum: Decimal {
        items.reduce(Decimal(0)) { $0 + $1.paidAmount }
    }

    private var mainVsItemsDiff: Decimal {
        transactionGrossAmount - itemsPaidSum
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        heroSection
                            .padding(.top, 8)
                            .padding(.bottom, 14)

                        if shouldShowFilterStrip {
                            HoloHairlineDivider()
                            filterStrip
                                .padding(.vertical, 12)
                            HoloHairlineDivider()
                        } else {
                            HoloHairlineDivider()
                        }

                        if items.isEmpty {
                            Text(String(localized: "这笔账单还没有商品明细。"))
                                .font(.system(size: 14))
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 48)
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(filteredItems) { item in
                                    lineItemRow(item)
                                }
                            }
                        }

                        if items.count <= 2 && items.allSatisfy({ ($0.specText ?? "").isEmpty }) {
                            Text(String(localized: "规格不全不影响记账，需要比价时点行补全即可。"))
                                .font(.system(size: 13))
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .frame(maxWidth: .infinity)
                                .multilineTextAlignment(.center)
                                .padding(.top, 28)
                                .padding(.bottom, 16)
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.system(size: 12.5))
                                .foregroundStyle(Color.holoToolError)
                                .padding(.top, 12)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 28)
                }

                if isDraftMode {
                    VStack(spacing: 0) {
                        HoloHairlineDivider()
                        Text(String(localized: "核对完成后返回卡片点击「确认」即可一并入账"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                    }
                    .background(Color.holoToolBackground)
                } else if items.count >= 2 {
                    VStack(spacing: 0) {
                        HoloHairlineDivider()
                        Button {
                            showSplitConfirm = true
                        } label: {
                            Text(String(localized: "一键拆为独立账单"))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.holoSecondary)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                    }
                    .background(Color.holoToolBackground)
                }
            }
            .background(Color.holoToolBackground.ignoresSafeArea())
            .navigationTitle(Text(isDraftMode ? String(localized: "核对购物明细") : String(localized: "购物明细")))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "关闭")) {
                        dismiss()
                    }
                    .foregroundStyle(Color.holoToolTextSecondary)
                }
            }
            .holoBottomConfirm(
                isPresented: $showSplitConfirm,
                title: String(localized: "拆分为多笔独立账单？"),
                message: String(localized: "将按当前 \(items.count) 件商品拆成独立流水，并把原「\(merchantTitle)」总账移入回收站；账户余额与总支出保持不变。"),
                confirmTitle: String(localized: "确认拆分"),
                presentation: .sheet
            ) {
                performSplit()
            }
        }
        .task(id: modeTaskKey) {
            reload()
        }
    }

    // MARK: - 抬头与分摊说明

    private var heroSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(merchantTitle) · \(Self.dayFormatter.string(from: transactionDate))")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if !accountName.isEmpty {
                    Text(accountName)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                }
            }

            Text("¥\(transactionGrossAmount.formattedAsCurrency())")
                .font(.holoHeroNumber(size: 32))
                .monospacedDigit()
                .foregroundStyle(Color.holoToolText)
                .padding(.top, 2)

            if let meta {
                HStack(alignment: .center, spacing: 8) {
                    Text(summaryFormula(meta: meta))
                        .font(.system(size: 12.5))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    Button {
                        withAnimation(HoloAnimation.quick) {
                            showAllocationBreakdown.toggle()
                        }
                    } label: {
                        Text(showAllocationBreakdown ? String(localized: "收起分摊") : String(localized: "分摊说明"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.holoToolInfo)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)

                if showAllocationBreakdown {
                    allocationPanel(meta: meta)
                        .padding(.top, 6)
                }

                if let warning = meta.warningReason, !warning.isEmpty {
                    Text(warning)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolWarning)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.holoToolWarning.opacity(0.09))
                        )
                        .padding(.top, 6)
                }
            }

            if abs(mainVsItemsDiff) > (Decimal(string: "0.01") ?? 0.01) {
                Text(String(localized: "明细合计 ¥\(itemsPaidSum.formattedAsCurrency())，与主账单相差 ¥\(mainVsItemsDiff.formattedAsCurrency())（统计中差额自动归入「\(parentCategoryName)」）。"))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolWarning)
                    .padding(.top, 4)
            }

            if distinctCategoryBuckets.count >= 2 {
                Text(String(localized: "大账按单笔计总支出，分类统计与预算将按明细自动拆入 \(distinctCategoryBuckets.count) 个分类"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.holoToolInset)
                    )
                    .padding(.top, 6)
            }
        }
    }

    private func summaryFormula(meta: TransactionReceiptMetaSnapshot) -> String {
        var parts = [String(localized: "标价 ¥\(meta.listTotal.formattedAsCurrency())")]
        if meta.shippingFee > 0 {
            parts.append(String(localized: "+ 运费 ¥\(meta.shippingFee.formattedAsCurrency())"))
        }
        if meta.discountTotal > 0 {
            parts.append(String(localized: "− 优惠 ¥\(meta.discountTotal.formattedAsCurrency())"))
        }
        return parts.joined(separator: " ")
    }

    private func allocationPanel(meta: TransactionReceiptMetaSnapshot) -> some View {
        VStack(spacing: 6) {
            allocLine(String(localized: "商品标价合计"), value: "¥\(meta.listTotal.formattedAsCurrency())")
            if meta.shippingFee > 0 {
                allocLine(String(localized: "运费/附加费（按比例分摊）"), value: "+¥\(meta.shippingFee.formattedAsCurrency())")
            }
            if meta.discountTotal > 0 {
                allocLine(String(localized: "整单优惠/满减（按比例分摊）"), value: "−¥\(meta.discountTotal.formattedAsCurrency())")
            }
            if meta.residualAmount > 0 {
                allocLine(String(localized: "未识别差额（未强摊拉高单价）"), value: "¥\(meta.residualAmount.formattedAsCurrency())")
            }
            HoloHairlineDivider()
            HStack {
                Text(String(localized: "小账实付合计"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Text("¥\(itemsPaidSum.formattedAsCurrency())")
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolText)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.holoToolInset)
        )
    }

    private func allocLine(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.holoToolTextSecondary)
            Spacer()
            Text(value)
                .font(.system(size: 12.5))
                .monospacedDigit()
                .foregroundStyle(Color.holoToolTextSecondary)
        }
    }

    // MARK: - 分类筛选条

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(title: String(localized: "全部 \(items.count)"), active: selectedFilter == .all, isWarning: false) {
                    selectedFilter = .all
                    editingItemID = nil
                }
                ForEach(Array(distinctCategoryBuckets.enumerated()), id: \.offset) { _, bucket in
                    let isSelected = selectedFilter == .category(bucket.id)
                    filterChip(
                        title: "\(bucket.label) ¥\(bucket.total.formattedAsCurrency())",
                        active: isSelected,
                        isWarning: false
                    ) {
                        selectedFilter = .category(bucket.id)
                        editingItemID = nil
                    }
                }
                if flaggedCount > 0 {
                    filterChip(
                        title: String(localized: "待核对 \(flaggedCount)"),
                        active: selectedFilter == .needsReview,
                        isWarning: true
                    ) {
                        selectedFilter = .needsReview
                        editingItemID = nil
                    }
                }
            }
        }
    }

    private func filterChip(title: String, active: Bool, isWarning: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(
                    active
                        ? Color.holoToolBackground
                        : (isWarning ? Color.holoToolWarning : Color.holoToolTextSecondary)
                )
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(
                            active
                                ? (isWarning ? Color.holoToolWarning : Color.holoToolText)
                                : Color.clear
                        )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            active
                                ? Color.clear
                                : (isWarning ? Color.holoToolWarning.opacity(0.4) : Color.holoToolBorder),
                            lineWidth: 0.5
                        )
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 明细行与行内轻编辑

    private func lineItemRow(_ item: TransactionLineItemSnapshot) -> some View {
        let isEditing = editingItemID == item.id
        let categoryLabel = item.categoryId.flatMap { categoryLabelByID[$0] } ?? parentCategoryName
        let specPart: String = {
            if let spec = item.specText, !spec.isEmpty {
                let qtyStr = item.quantity == floor(item.quantity)
                    ? String(Int(item.quantity))
                    : String(format: "%.1f", item.quantity)
                return "\(spec) × \(qtyStr)"
            }
            return String(localized: "未识别规格")
        }()
        let metaText = [specPart, item.unitPriceLabel, categoryLabel]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        return VStack(spacing: 0) {
            Button {
                if isEditing {
                    editingItemID = nil
                } else {
                    draftSpec = item.specText ?? ""
                    draftCategoryID = item.categoryId ?? parentCategoryID
                    draftPaidText = NSDecimalNumber(decimal: item.paidAmount).stringValue
                    editingItemID = item.id
                }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.normalizedName)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(Color.holoToolText)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if item.needsReview {
                                Text(item.reviewHint ?? String(localized: "待核对"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Color.holoToolWarning)
                            }
                        }
                        Text(metaText)
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("¥\(item.paidAmount.formattedAsCurrency())")
                            .font(.system(size: 14.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolText)
                        if item.listAmount != item.paidAmount {
                            Text(String(localized: "标价 ¥\(item.listAmount.formattedAsCurrency())"))
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
                        }
                    }
                }
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isEditing {
                inlineEditor(for: item)
                    .padding(.bottom, 14)
            }

            HoloHairlineDivider()
        }
        .padding(.horizontal, item.needsReview ? 8 : 0)
        .background(
            item.needsReview
                ? RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.holoToolWarning.opacity(0.06))
                : nil
        )
    }

    private func inlineEditor(for item: TransactionLineItemSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "规格"))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    TextField(String(localized: "如 2L / 500g"), text: $draftSpec)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.holoToolSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                        )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "实付金额"))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    TextField("0.00", text: $draftPaidText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        #if canImport(UIKit)
                        .keyboardType(.decimalPad)
                        #endif
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.holoToolSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                        )
                }
            }

            if !categories.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "归属分类（仅限账本已有分类）"))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Picker("", selection: $draftCategoryID) {
                        ForEach(categories) { option in
                            Text(option.label).tag(Optional(option.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .frame(height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.holoToolSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                    )
                }
            }

            HStack {
                if isDraftMode && items.count > 1 {
                    Button(String(localized: "移除此项")) {
                        removeDraftItem(itemID: item.id)
                    }
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.holoToolError)
                    .buttonStyle(.plain)
                }
                Spacer()
                Button(String(localized: "取消")) {
                    editingItemID = nil
                }
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolTextSecondary)
                .buttonStyle(.plain)
                .padding(.horizontal, 10)

                Button(String(localized: "保存")) {
                    saveInlineEdit(itemID: item.id)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.holoToolAction)
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
        }
    }

    // MARK: - 数据与操作

    private func reload() {
        let finRepo = FinanceRepository.shared
        let allCats = finRepo.getAllCategoriesSync().filter { $0.transactionType == .expense }
        let nameById = Dictionary(allCats.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        categories = allCats.map { cat in
            if let pid = cat.parentId, let parentName = nameById[pid] {
                return CategoryOption(id: cat.id, label: "\(parentName) · \(cat.name)")
            }
            return CategoryOption(id: cat.id, label: cat.name)
        }

        switch mode {
        case .persisted(let transactionID):
            guard let tx = finRepo.findTransaction(by: transactionID) else { return }
            merchantTitle = (tx.note?.isEmpty == false ? tx.note! : nil) ?? tx.category?.name ?? String(localized: "购物")
            transactionDate = tx.date
            transactionGrossAmount = tx.amount.decimalValue
            accountName = tx.account?.name ?? ""
            parentCategoryID = tx.category?.id
            parentCategoryName = tx.category?.name ?? String(localized: "未分类")

            let itemRepo = TransactionLineItemRepository.shared
            meta = itemRepo.fetchMeta(for: transactionID)
            items = itemRepo.fetchItems(for: transactionID)

        case .draft(let messageID, let draftMerchant, let grossAmount, let parentName, let dateText):
            merchantTitle = draftMerchant.isEmpty ? String(localized: "购物") : draftMerchant
            transactionGrossAmount = grossAmount
            accountName = ""
            parentCategoryName = parentName ?? String(localized: "未分类")
            if let dateText, let parsed = Self.isoDayFormatter.date(from: dateText) {
                transactionDate = parsed
            }
            guard let detail = ReceiptLineItemDraftStore.shared.load(forMessageID: messageID) else {
                draftDetail = nil
                items = []
                meta = nil
                return
            }
            draftDetail = detail
            if draftItemIDs.count != detail.items.count {
                draftItemIDs = detail.items.map { _ in UUID() }
            }
            let categoryEntries = allCats.map {
                ReceiptLineItemCategoryMatcher.CategoryEntry(id: $0.id, name: $0.name, parentId: $0.parentId)
            }
            meta = TransactionReceiptMetaSnapshot(
                transactionId: messageID,
                merchant: detail.merchant,
                listTotal: Decimal(detail.listTotal),
                shippingFee: Decimal(detail.shippingFee),
                discountTotal: Decimal(detail.discountTotal),
                paidTotal: Decimal(detail.paidTotal),
                allocationModeRaw: detail.allocationMode,
                residualAmount: Decimal(detail.residualAmount),
                warningReason: detail.warningReason
            )
            items = detail.items.enumerated().map { idx, item in
                let validUserCat = item.userSelectedCategoryId.flatMap { nameById[$0] != nil ? $0 : nil }
                let resolvedCatID = validUserCat ?? ReceiptLineItemCategoryMatcher.matchCategoryID(
                    for: ReceiptLineItemCategoryMatcher.Query(
                        rawName: item.rawName,
                        normalizedName: item.normalizedName,
                        categoryCandidate: item.categoryCandidate,
                        normalizedCategoryCandidate: item.normalizedCategoryCandidate,
                        semanticCategoryHint: item.semanticCategoryHint,
                        attributeTags: item.attributeTags
                    ),
                    in: categoryEntries,
                    parentCategoryID: parentCategoryID
                )
                return TransactionLineItemSnapshot(
                    id: draftItemIDs[idx],
                    transactionId: messageID,
                    sortOrder: idx,
                    rawName: item.rawName,
                    normalizedName: item.normalizedName,
                    brand: item.brand,
                    merchant: detail.merchant,
                    specText: item.specText,
                    standardAmount: item.standardAmount,
                    standardUnit: item.standardUnit,
                    quantity: item.quantity,
                    listAmount: Decimal(item.listAmount),
                    paidAmount: Decimal(item.paidAmount),
                    unitPricePerStandard: item.unitPricePerStandard,
                    unitPriceLabel: item.unitPriceLabel,
                    categoryId: resolvedCatID,
                    categoryCandidate: item.normalizedCategoryCandidate ?? item.categoryCandidate,
                    attributeTags: item.attributeTags,
                    needsReview: item.needsReview,
                    reviewHint: item.reviewHint,
                    purchasedAt: transactionDate
                )
            }
        }

        if selectedFilter == .needsReview && flaggedCount == 0 {
            selectedFilter = .all
        }
    }

    private func saveInlineEdit(itemID: UUID) {
        let trimmedSpec = draftSpec.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedPaid = Decimal(string: draftPaidText.trimmingCharacters(in: .whitespacesAndNewlines))

        switch mode {
        case .persisted:
            do {
                try TransactionLineItemRepository.shared.updateLineItem(
                    id: itemID,
                    specText: trimmedSpec,
                    categoryId: draftCategoryID,
                    paidAmount: parsedPaid,
                    markReviewed: true,
                    postNotification: true
                )
                editingItemID = nil
                errorMessage = nil
                reload()
                onChanged?()
            } catch {
                errorMessage = String(localized: "保存失败，请重试。")
            }

        case .draft(let messageID, _, _, _, _):
            guard var detail = draftDetail,
                  let idx = draftItemIDs.firstIndex(of: itemID),
                  detail.items.indices.contains(idx) else {
                return
            }
            var item = detail.items[idx]
            let specValue = trimmedSpec.isEmpty ? nil : trimmedSpec
            item.specText = specValue
            if let parsedPaid, parsedPaid > 0 {
                item.paidAmount = NSDecimalNumber(decimal: parsedPaid).doubleValue
            }
            item.userSelectedCategoryId = draftCategoryID
            let parsedSpec = ReceiptSpecUnitCalculator.parseSpec(specValue, quantity: item.quantity)
            let unitResult = ReceiptSpecUnitCalculator.computeUnitPrice(
                paidAmount: Decimal(item.paidAmount),
                parsed: parsedSpec
            )
            item.standardAmount = parsedSpec?.standardAmount
            item.standardUnit = parsedSpec?.standardUnit
            item.unitPricePerStandard = unitResult?.unitPricePerStandard
            item.unitPriceLabel = unitResult?.unitPriceLabel
            item.needsReview = false
            item.reviewHint = nil
            detail.items[idx] = item

            ReceiptLineItemDraftStore.shared.save(detail, forMessageID: messageID)
            editingItemID = nil
            errorMessage = nil
            reload()
            onChanged?()
        }
    }

    private func removeDraftItem(itemID: UUID) {
        guard case .draft(let messageID, _, _, _, _) = mode,
              var detail = draftDetail,
              let idx = draftItemIDs.firstIndex(of: itemID),
              detail.items.count > 1,
              detail.items.indices.contains(idx) else {
            return
        }
        detail.items.remove(at: idx)
        draftItemIDs.remove(at: idx)
        for i in detail.items.indices {
            detail.items[i].index = i
        }
        ReceiptLineItemDraftStore.shared.save(detail, forMessageID: messageID)
        editingItemID = nil
        errorMessage = nil
        reload()
        onChanged?()
    }

    private func performSplit() {
        guard case .persisted(let transactionID) = mode else { return }
        do {
            let created = try TransactionLineItemRepository.shared.splitTransactionIntoStandalone(
                transactionId: transactionID
            )
            if !created.isEmpty {
                onChanged?()
                dismiss()
            }
        } catch {
            errorMessage = String(localized: "拆分失败，请稍后重试。")
        }
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M月d日"
        return f
    }()

    private static let isoDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}
