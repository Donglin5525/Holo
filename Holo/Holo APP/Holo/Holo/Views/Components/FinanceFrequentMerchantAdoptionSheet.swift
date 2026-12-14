//
//  FinanceFrequentMerchantAdoptionSheet.swift
//  Holo
//
//  从旧账单整理常用标签（账单导入完成 / 统计页 / 标签管理页复用）
//  支持展开逐条勾选或剔除原始名称，笔数、金额与回填范围实时联动
//

import SwiftUI

struct FinanceMerchantAdoptionPayload: Identifiable {
    let id = UUID()
    let candidates: [FrequentMerchantCandidate]
}

struct FinanceFrequentMerchantAdoptionSheet: View {
    let candidates: [FrequentMerchantCandidate]
    var onComplete: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var selectedKeys: Set<String>
    @State private var excludedVariantsByKey: [String: Set<String>] = [:]
    @State private var ignoredKeys: Set<String> = []
    @State private var expandedKeys: Set<String> = []

    init(candidates: [FrequentMerchantCandidate], onComplete: (() -> Void)? = nil) {
        self.candidates = candidates
        self.onComplete = onComplete
        // 默认勾选前 3 个最高频项，其余由用户按需勾选
        let defaultChecked = candidates.prefix(3).map(\.normalizedKey)
        _selectedKeys = State(initialValue: Set(defaultChecked))
    }

    private var visibleCandidates: [FrequentMerchantCandidate] {
        candidates.filter { !ignoredKeys.contains($0.normalizedKey) }
    }

    private var selectedCandidates: [FrequentMerchantCandidate] {
        visibleCandidates.filter {
            selectedKeys.contains($0.normalizedKey) && !activeVariants(for: $0).isEmpty
        }
    }

    private var totalBackfillCount: Int {
        selectedCandidates.reduce(0) { sum, item in
            sum + activeVariants(for: item).reduce(0) { $0 + $1.count }
        }
    }

    private func activeVariants(for item: FrequentMerchantCandidate) -> [FrequentMerchantVariant] {
        let excluded = excludedVariantsByKey[item.normalizedKey] ?? []
        return item.variants.filter { !excluded.contains($0.rawName) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            HoloHairlineDivider()

            if visibleCandidates.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Text("没有新的常用名称")
                        .font(.custom("HoloNoteSerif-Regular", size: 17))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("勾选需要的转为标签，自动归入对应旧账单")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .padding(.top, 14)
                            .padding(.bottom, 10)

                        HoloHairlineDivider()

                        ForEach(visibleCandidates) { item in
                            merchantRow(item)
                            HoloHairlineDivider()
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 24)
                }
            }

            HoloHairlineDivider()
            footer
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
    }

    private var header: some View {
        HStack {
            Button {
                dismiss()
                onComplete?()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(width: 32, height: 32)
                    .background(Color.holoToolInset, in: Circle())
            }
            .buttonStyle(.plain)

            Spacer()

            Text("整理常用标签")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.holoToolText)

            Spacer()

            Button("跳过") {
                dismiss()
                onComplete?()
            }
            .font(.system(size: 14))
            .foregroundStyle(Color.holoToolTextSecondary)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func merchantRow(_ item: FrequentMerchantCandidate) -> some View {
        let isGroupChecked = selectedKeys.contains(item.normalizedKey)
        let isExpanded = expandedKeys.contains(item.normalizedKey)
        let keptVariants = activeVariants(for: item)
        let hasMultipleVariants = item.variants.count > 1
        let hasPartialExclusion = keptVariants.count < item.variants.count

        // 已勾选时展示保留子项的实时合计；未勾选时展示整组原始合计
        let displayCount = isGroupChecked
            ? keptVariants.reduce(0) { $0 + $1.count }
            : item.transactionCount
        let displayAmount = isGroupChecked
            ? keptVariants.reduce(Decimal(0)) { $0 + $1.amount }
            : item.totalAmount

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    toggleGroup(item)
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(isGroupChecked ? Color.holoToolText : Color.clear)
                                .frame(width: 22, height: 22)
                            Circle()
                                .strokeBorder(isGroupChecked ? Color.holoToolText : Color.holoToolBorder, lineWidth: 1.2)
                                .frame(width: 22, height: 22)
                            if isGroupChecked {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.holoToolBackground)
                            }
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.displayName)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.holoToolText)
                            if hasMultipleVariants && !isExpanded {
                                if isGroupChecked && hasPartialExclusion {
                                    Text(String(localized: "已选 \(keptVariants.count)/\(item.variants.count) 条名称"))
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.holoToolAction)
                                } else {
                                    Text(item.variants.prefix(2).map(\.rawName).joined(separator: " · "))
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.holoToolTextSecondary)
                                        .lineLimit(1)
                                }
                            }
                        }

                        Spacer()

                        VStack(alignment: .trailing, spacing: 2) {
                            Text("¥\(displayAmount.formattedAsCurrency())")
                                .font(.system(size: 14.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(isGroupChecked ? Color.holoToolText : Color.holoToolTextSecondary)
                            Text(String(localized: "\(displayCount) 笔"))
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(Color.holoToolTextSecondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    FinanceTagRepository.shared.ignoreMerchantCandidate(item.normalizedKey)
                    selectedKeys.remove(item.normalizedKey)
                    excludedVariantsByKey.removeValue(forKey: item.normalizedKey)
                    ignoredKeys.insert(item.normalizedKey)
                } label: {
                    Text("忽略")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }

            if hasMultipleVariants {
                VStack(alignment: .leading, spacing: 0) {
                    if isExpanded {
                        VStack(spacing: 0) {
                            ForEach(item.variants) { variant in
                                variantSubRow(item: item, variant: variant, isGroupChecked: isGroupChecked)
                            }
                        }
                        .padding(.bottom, 6)
                    }

                    Button {
                        if isExpanded {
                            expandedKeys.remove(item.normalizedKey)
                        } else {
                            expandedKeys.insert(item.normalizedKey)
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(
                                isExpanded
                                    ? String(localized: "收起")
                                    : String(localized: "展开核对 \(item.variants.count) 条名称")
                            )
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 34)
            }
        }
        .padding(.vertical, 12)
    }

    private func variantSubRow(
        item: FrequentMerchantCandidate,
        variant: FrequentMerchantVariant,
        isGroupChecked: Bool
    ) -> some View {
        let excluded = excludedVariantsByKey[item.normalizedKey] ?? []
        let isVariantChecked = isGroupChecked && !excluded.contains(variant.rawName)

        return Button {
            toggleVariant(item: item, rawName: variant.rawName)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: isVariantChecked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14))
                    .foregroundStyle(isVariantChecked ? Color.holoToolText : Color.holoToolBorder)

                Text(variant.rawName)
                    .font(.system(size: 13))
                    .foregroundStyle(isVariantChecked ? Color.holoToolText : Color.holoToolTextSecondary.opacity(0.65))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 8)

                Text(String(localized: "\(variant.count) 笔 · ¥\(variant.amount.formattedAsCurrency())"))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(isVariantChecked ? Color.holoToolTextSecondary : Color.holoToolTextSecondary.opacity(0.5))
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            HoloHairlineDivider().opacity(0.6)
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Button {
                applySelection()
            } label: {
                Text(
                    selectedCandidates.isEmpty
                        ? String(localized: "完成")
                        : String(localized: "转为标签（\(selectedCandidates.count)）· 回填 \(totalBackfillCount) 笔")
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.holoPrimary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - 勾选联动逻辑

    private func toggleGroup(_ item: FrequentMerchantCandidate) {
        let key = item.normalizedKey
        if selectedKeys.contains(key) {
            selectedKeys.remove(key)
        } else {
            selectedKeys.insert(key)
            // 若此前把子项全剔光了，重新勾整组时恢复全选子项
            if activeVariants(for: item).isEmpty {
                excludedVariantsByKey.removeValue(forKey: key)
            }
        }
    }

    private func toggleVariant(item: FrequentMerchantCandidate, rawName: String) {
        let key = item.normalizedKey
        let allNames = Set(item.variants.map(\.rawName))

        if !selectedKeys.contains(key) {
            // 整组原本未勾，用户单独点亮某一条子项 -> 勾选整组且仅保留这一条
            selectedKeys.insert(key)
            var others = allNames
            others.remove(rawName)
            excludedVariantsByKey[key] = others
            return
        }

        var excluded = excludedVariantsByKey[key] ?? []
        if excluded.contains(rawName) {
            excluded.remove(rawName)
        } else {
            excluded.insert(rawName)
        }
        excludedVariantsByKey[key] = excluded

        // 所有子项都被剔除时，自动取消勾选整组（避免出现 0 笔空勾）
        if excluded.count >= allNames.count {
            selectedKeys.remove(key)
        }
    }

    private func applySelection() {
        let repo = FinanceTagRepository.shared
        var totalApplied = 0
        for item in selectedCandidates {
            let keptNames = Set(activeVariants(for: item).map(\.rawName))
            totalApplied += repo.adoptMerchantCandidate(item, selectedVariantNames: keptNames)
        }
        if !selectedCandidates.isEmpty {
            HoloToastCenter.shared.show(
                String(localized: "已新增 \(selectedCandidates.count) 个标签，回填 \(totalApplied) 笔账单"),
                type: .success
            )
        }
        dismiss()
        onComplete?()
    }
}
