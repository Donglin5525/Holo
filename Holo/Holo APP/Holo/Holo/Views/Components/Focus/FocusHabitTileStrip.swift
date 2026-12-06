//
//  FocusHabitTileStrip.swift
//  Holo
//
//  专注页签开始页的「今日习惯」横向卡片条：点一张就关联，再点「开始专注」。
//  做法参考 Forest 开始前选标签：用户本来就是为了专注才进这个页签，选对象应该是一眼一点的事；
//  卡片横向滑动，不换行、不堆成一团。（2026-12-05 东林验收反馈：不接受换行的小胶囊）
//

import SwiftUI

struct FocusHabitTileStrip: View {
    let tiles: [FocusHabitTile]
    @Binding var selected: FocusBinding

    var body: some View {
        if tiles.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("关联到").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.holoToolText)
                    Text("今天要做的习惯，点一个就关联").font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        noneTile
                        ForEach(tiles) { tile in habitTile(tile) }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var noneTile: some View {
        let on = !selected.isBound
        return Button { selected = .none } label: {
            card(isOn: on) {
                Image(systemName: "circle.dashed")
                    .holoIconSize(.md)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(width: 30, height: 30)
                Text("不关联").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.holoToolText)
                Text("单纯专注").font(.system(size: 10.5)).foregroundStyle(Color.holoToolTextSecondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func habitTile(_ tile: FocusHabitTile) -> some View {
        let on = selected.isSameTarget(as: tile.binding)
        let tint = HoloEntityPalette.color(forHex: tile.colorHex)
        return Button { selected = on ? .none : tile.binding } label: {
            card(isOn: on) {
                tile.iconView
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.12)))
                Text(tile.binding.title ?? "")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                Text(tile.isDoneToday ? String(localized: "今天已完成") : String(localized: "今天还没做"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func card<C: View>(isOn: Bool, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4, content: content)
            .padding(10)
            .frame(width: 104, height: 92, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(isOn ? Color.holoToolInset : Color.holoToolSurface))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(isOn ? Color.holoToolText : Color.holoToolBorder, lineWidth: isOn ? 1.5 : 0.5)
            )
    }
}

private extension FocusHabitTile {
    /// 复用习惯图标统一渲染（emoji / 自定义 / SF Symbol）
    @ViewBuilder var iconView: some View {
        if EmojiCatalog.isEmojiIcon(icon) {
            Text(icon).font(.system(size: 17))
        } else if isCustomIcon {
            Image(icon).renderingMode(.template).resizable().scaledToFit().frame(width: 17, height: 17)
        } else {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
        }
    }
}
