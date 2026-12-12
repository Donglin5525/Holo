//
//  PersonalMembershipCard.swift
//  Holo
//
//  个人页会员入口：用紧凑横条保留徽章与会员状态，大字体时允许自然增高。
//

import SwiftUI

struct PersonalMembershipCard: View {
    let isPlusActive: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: HoloSpacing.md) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                        emblem
                        membershipCopy
                    }
                } else {
                    HStack(spacing: HoloSpacing.md) {
                        emblem
                        membershipCopy
                    }
                }
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HoloPlusTheme.accentText)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, HoloSpacing.md)
        .padding(.vertical, HoloSpacing.sm + HoloSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HoloPlusTheme.darkGradient)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous)
                .stroke(HoloPlusTheme.strokeColor, lineWidth: 1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var emblem: some View {
        HoloPlusEmblem(size: 56, tier: isPlusActive ? .plus : .free)
    }

    private var membershipCopy: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            Text("Holo Plus")
                .holoText(.sectionTitle)
                .foregroundStyle(HoloPlusTheme.accentText)

            Text(isPlusActive ? String(localized: "会员权益已生效") : String(localized: "免费版 · 了解 Plus"))
                .holoText(.metadata)
                .foregroundStyle(HoloPlusTheme.subtleText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 个人页纸本 Holo Plus 入口块（2026-12-02 融合金线麦穗徽章）

/// 免费态 = 深墨实心纸块 + 银灰素描肖像章 + 底部分隔导引行；
/// 已开通态 = 发丝深墨线框 + 左侧深墨圆章托底的金线麦穗徽章（亮/暗纸底皆清晰）。
struct PersonalPlusEntry: View {
    let isPlusActive: Bool

    var body: some View {
        Group {
            if isPlusActive {
                activeFrame
            } else {
                freeSlab
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            isPlusActive
                ? Text("Holo Plus，已开通，会员权益已生效")
                : Text("Holo Plus，免费版，了解 Plus")
        )
    }

    private var freeSlab: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Holo Plus")
                        .font(.holoEditorialSerifFixed(size: 22, bold: true))
                        .foregroundStyle(Color.holoPlusSlabInk)
                    Text("更多 AI 额度、5 分钟长语音与全部小组件")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoPlusSlabInkSoft)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HoloPlusEmblem(size: 50, tier: .free)
            }

            Rectangle()
                .fill(Color.holoPlusSlabRule)
                .frame(height: HoloPaperMetrics.hairline)
                .padding(.top, 12)

            HStack {
                Text("免费版")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoPlusSlabInk)
                Spacer()
                Text("了解 Plus\u{3000}→")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoPlusSlabInk)
            }
            .padding(.top, 11)
        }
        .padding(.top, 16)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.holoPlusSlabFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.holoPlusSlabRule, lineWidth: HoloPaperMetrics.hairline)
        )
    }

    private var activeFrame: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color.holoPlusSlabFill)
                    .frame(width: 52, height: 52)
                HoloPlusEmblem(size: 38, tier: .plus)
            }
            .overlay(
                Circle()
                    .strokeBorder(Color.holoPlusMedallionRing, lineWidth: 0.75)
            )
            .fixedSize()

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Holo Plus")
                        .font(.holoEditorialSerifFixed(size: 20, bold: true))
                        .foregroundStyle(Color.holoInkDeep)
                    Spacer(minLength: 4)
                    HStack(spacing: 5) {
                        Text("已开通")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(Color.holoInkSoft)
                            .accessibilityHidden(true)
                    }
                }
                Text("会员权益已生效")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.holoInkDeep, lineWidth: 0.75)
        )
    }
}
