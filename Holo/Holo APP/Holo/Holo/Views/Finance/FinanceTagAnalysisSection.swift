//
//  FinanceTagAnalysisSection.swift
//  Holo
//
//  财务统计页 · 标签与对象横向排行区块（含克制稀疏态与历史高频商户发现入口）
//

import SwiftUI

struct FinanceTagAnalysisSection: View {
    let dateRange: ClosedRange<Date>?
    var scope: StatisticsScope = .all
    var onSelectTag: ((String) -> Void)? = nil

    @State private var stats: [FinanceTagStat] = []
    @State private var merchantAdoptionPayload: FinanceMerchantAdoptionPayload? = nil
    @State private var fallbackSelectedTag: String? = nil

    private var objectStats: [FinanceTagStat] {
        stats.filter { $0.isObject }
    }

    private var generalStats: [FinanceTagStat] {
        stats.filter { !$0.isObject }
    }

    private var totalTaggedCount: Int {
        stats.reduce(0) { $0 + $1.count }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if stats.isEmpty {
                emptyOrSparsePrompt(count: 0)
            } else {
                if !objectStats.isEmpty {
                    rankGroup(title: String(localized: "花给谁"), items: objectStats, highlightFirst: true)
                }

                if !generalStats.isEmpty {
                    rankGroup(title: String(localized: "高频标签"), items: Array(generalStats.prefix(8)), highlightFirst: objectStats.isEmpty)
                }

                if totalTaggedCount <= 3 {
                    emptyOrSparsePrompt(count: totalTaggedCount)
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: dateRange?.lowerBound) { _, _ in reload() }
        .onChange(of: dateRange?.upperBound) { _, _ in reload() }
        .onChange(of: scope) { _, _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .financeTagsDidChange)) { _ in reload() }
        .sheet(item: $merchantAdoptionPayload) { payload in
            FinanceFrequentMerchantAdoptionSheet(candidates: payload.candidates) {
                reload()
            }
        }
        .sheet(isPresented: Binding(
            get: { fallbackSelectedTag != nil },
            set: { if !$0 { fallbackSelectedTag = nil } }
        )) {
            if let name = fallbackSelectedTag {
                NavigationStack {
                    FinanceTagDetailView(tagName: name, showsCloseButton: true)
                }
            }
        }
    }

    private func rankGroup(title: String, items: [FinanceTagStat], highlightFirst: Bool) -> some View {
        let maxAmount = items.map(\.netExpense).max() ?? 1
        let safeMax = maxAmount > 0 ? NSDecimalNumber(decimal: maxAmount).doubleValue : 1

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Text(String(localized: "\(items.count) 项"))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(.bottom, 10)

            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let ratio = max(0.04, NSDecimalNumber(decimal: item.netExpense).doubleValue / safeMax)
                Button {
                    if let onSelectTag {
                        onSelectTag(item.name)
                    } else {
                        fallbackSelectedTag = item.name
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            HStack(spacing: 6) {
                                Text(item.name)
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(Color.holoToolText)
                                Text(String(localized: "\(item.count) 笔"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.holoToolTextSecondary)
                            }
                            Spacer()
                            Text("¥\(item.netExpense.formattedAsCurrency())")
                                .font(.system(size: 14.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Color.holoToolText)
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.holoToolInset)
                                    .frame(height: 4)
                                Capsule()
                                    .fill((highlightFirst && index == 0) ? Color.holoToolAction : Color.holoToolText)
                                    .frame(width: geo.size.width * CGFloat(ratio), height: 4)
                            }
                        }
                        .frame(height: 4)
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay(alignment: .bottom) { HoloHairlineDivider() }
            }
        }
    }

    private func emptyOrSparsePrompt(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(
                count == 0
                    ? String(localized: "还没有带标签的账单。")
                    : String(localized: "多记几笔，这里会慢慢清晰起来。")
            )
            .font(.custom("HoloNoteSerif-Regular", size: 15))
            .foregroundStyle(Color.holoToolTextSecondary)

            Button {
                let candidates = FinanceTagRepository.shared.discoverFrequentMerchants(minCount: 3)
                if candidates.isEmpty {
                    HoloToastCenter.shared.show(String(localized: "暂无新的高频商户"), type: .info)
                } else {
                    merchantAdoptionPayload = FinanceMerchantAdoptionPayload(candidates: candidates)
                }
            } label: {
                HStack(spacing: 4) {
                    Text("从旧账单整理常用标签")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                }
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color.holoToolAction)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 8)
    }

    private func reload() {
        stats = FinanceTagRepository.shared.tagStats(in: dateRange, scope: scope)
    }
}
