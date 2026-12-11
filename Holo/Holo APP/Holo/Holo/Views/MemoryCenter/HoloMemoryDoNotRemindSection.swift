//
//  HoloMemoryDoNotRemindSection.swift
//  Holo
//
//  记忆中心底部「不再提醒的事」纸本无卡区块：
//  - 展示用户在「今天」「一个发现」或画像中否决过的长期黑名单条目
//  - 仅在黑名单非空时展示，平时零打扰
//  - 支持一键恢复，立即落盘并失效今日缓存
//

import SwiftUI

struct HoloMemoryDoNotRemindSection: View {
    @Binding var store: PortraitStore
    let onRestored: (PortraitRejectedItem) -> Void

    private var sortedItems: [PortraitRejectedItem] {
        store.rejectedBlacklist.sorted { $0.rejectedAt > $1.rejectedAt }
    }

    var body: some View {
        if !sortedItems.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.xs) {
                    Text(String(localized: "不再提醒的事"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Text("\(sortedItems.count)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
                        .monospacedDigit()
                    Spacer(minLength: 0)
                }
                .padding(.top, 24)
                .padding(.bottom, 10)

                Rectangle()
                    .fill(Color.holoToolBorder)
                    .frame(height: 0.5)

                ForEach(Array(sortedItems.enumerated()), id: \.element.key) { index, item in
                    row(item)
                    if index < sortedItems.count - 1 {
                        Rectangle()
                            .fill(Color.holoToolBorder)
                            .frame(height: 0.5)
                    }
                }
            }
        }
    }

    private func row(_ item: PortraitRejectedItem) -> some View {
        HStack(alignment: .center, spacing: HoloSpacing.md) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.statement)
                    .font(.system(size: 14.5))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Text(subtitleText(for: item))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Button {
                if let removed = HoloPortraitSynthesisRuntime.restoreRejectedEntry(key: item.key) {
                    withAnimation(HoloAnimation.quick) {
                        store = HoloPortraitSynthesisRuntime.loadStore()
                    }
                    onRestored(removed)
                }
            } label: {
                Text(String(localized: "恢复"))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Color.holoToolAction)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "恢复提醒：\(item.statement)"))
        }
        .padding(.vertical, 8)
    }

    private func subtitleText(for item: PortraitRejectedItem) -> String {
        let dateString = Self.dateFormatter.string(from: item.rejectedAt)
        if let reason = item.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            return "\(reason) · \(dateString)"
        }
        return dateString
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale.current
        f.setLocalizedDateFormatFromTemplate("Md")
        return f
    }()
}
