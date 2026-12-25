import SwiftUI

// 往期发现（方向 A · 纸本编年列表 · 2026-12-14 重构）：
// 去掉每条重复的「Holo 看出来的一件事」角标与外层白卡，按周分组、细线分隔、衬线标题。
struct DiscoveryInsightArchiveView: View {
    let entries: [DiscoveryInsightArchive.Entry]
    let onClose: () -> Void

    var body: some View {
        HoloSheetScaffold(title: "往期发现", onClose: onClose) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    if entries.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Rectangle()
                                .fill(Color.holoToolBorder)
                                .frame(width: 28, height: 1.5)
                            Text("还没有看过的发现")
                                .font(.holoEditorialSerifFixed(size: 20, bold: true))
                                .foregroundStyle(Color.holoToolText)
                            Text("你看过的发现都会按时间留在这里。")
                                .font(.system(size: 14))
                                .foregroundStyle(Color.holoToolTextSecondary)
                        }
                        .padding(.top, 64)
                    } else {
                        ForEach(groups, id: \.title) { group in
                            DiscoveryArchiveGroup(title: group.title, entries: group.entries)
                        }
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, HoloSpacing.md)
                .padding(.bottom, HoloSpacing.xl)
            }
        }
        .presentationDetents([.large])
    }

    private var groups: [(title: String, entries: [DiscoveryInsightArchive.Entry])] {
        var result: [(title: String, entries: [DiscoveryInsightArchive.Entry])] = []
        for entry in entries {
            let title = DiscoveryPlusCopy.weekTitle(for: entry.consumedAt)
            if let index = result.firstIndex(where: { $0.title == title }) {
                result[index].entries.append(entry)
            } else {
                result.append((title, [entry]))
            }
        }
        return result
    }
}

private struct DiscoveryArchiveGroup: View {
    let title: String
    let entries: [DiscoveryInsightArchive.Entry]

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M 月 d 日"
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.holoToolTextSecondary.opacity(0.85))
                .padding(.bottom, 6)

            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { HoloHairlineDivider() }
                entryRow(entry)
            }
        }
    }

    private func entryRow(_ entry: DiscoveryInsightArchive.Entry) -> some View {
        let domainLine = entry.sourceDomains
            .compactMap { DiscoveryInsightCardView.domainTitles[$0] }
            .joined(separator: " × ")

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                if !domainLine.isEmpty {
                    Text(domainLine)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.85))
                }
                Spacer()
                Text(Self.dayFormatter.string(from: entry.consumedAt))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.85))
            }
            Text(entry.title)
                .font(.holoEditorialSerifFixed(size: 17, bold: true))
                .foregroundStyle(Color.holoToolText)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
            Text(entry.body)
                .font(.system(size: 13.5))
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}
