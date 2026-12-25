//
//  BodyLoadOverlays.swift
//  Holo
//
//  身体负荷底锚定浮层（遵守设计规范 §7 禁用半空弹窗）：
//  1. BodyLoadThoughtCaptureOverlay：选「事多心累」后顺手存入「想法」
//  2. BodyLoadSamplingTipOverlay：说明 Apple Watch 默认 2–4 小时采样间隔与可选高频途径
//

import SwiftUI

struct BodyLoadThoughtCaptureOverlay: View {
    let tag: BodyLoadCalibrationTag
    let peakWindowText: String?
    @Binding var draftText: String
    let onSaveCalibrationOnly: () -> Void
    let onSaveToThought: () -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.32)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    onDismiss()
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                Capsule()
                    .fill(Color.holoToolBorder)
                    .frame(width: 36, height: 4)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 14)

                Text("顺手记入「想法」")
                    .font(.holoEditorialSerif(size: 18, bold: true))
                    .foregroundStyle(Color.holoToolText)

                Text(subtitleText)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)

                TextField("补充此刻的感受或原因…", text: $draftText, axis: .vertical)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(2...4)
                    .padding(12)
                    .background(Color.holoToolInset)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
                    .padding(.top, 12)
                    .accessibilityIdentifier("health.bodyLoad.thoughtDraftField")

                HStack(spacing: 10) {
                    Button("仅保存校准") {
                        onSaveCalibrationOnly()
                    }
                    .buttonStyle(.holoSecondaryFullWidth)
                    .accessibilityIdentifier("health.bodyLoad.saveCalOnly")

                    Button("存入想法") {
                        onSaveToThought()
                    }
                    .buttonStyle(.holoPrimaryFullWidth)
                    .accessibilityIdentifier("health.bodyLoad.saveThought")
                }
                .padding(.top, 14)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 28)
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: 24,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 24,
                    style: .continuous
                )
                .fill(Color.holoToolSurface)
                .ignoresSafeArea(edges: .bottom)
            )
            .overlay(alignment: .top) {
                HoloHairlineDivider()
            }
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
        .accessibilityAddTraits(.isModal)
    }

    private var subtitleText: String {
        let peak = peakWindowText ?? String(localized: "今天")
        return String(localized: "已将 \(peak) 标记为「\(tag.title)」。是否同时留下一条简短想法，方便日后周报回看？")
    }
}

struct BodyLoadSamplingTipOverlay: View {
    let onDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.32)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    onDismiss()
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                Capsule()
                    .fill(Color.holoToolBorder)
                    .frame(width: 36, height: 4)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 14)

                Text("关于 Apple Watch 采样频率")
                    .font(.holoEditorialSerif(size: 18, bold: true))
                    .foregroundStyle(Color.holoToolText)

                Text("默认情况下，Apple Watch 在夜间睡眠期间采样最连续，白天每隔约 2～4 小时在手腕安静时自动测一次，因此时间轨上的空白代表未采样而非异常。算法会自动排除睡眠（含回笼觉/午睡）、运动恢复期及日常快走活动干扰，并结合同期心率交叉验证。")
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)

                Text("如果你希望白天每 15～30 分钟就有一条记录，可在系统「健康 → 心脏 → 房颤历史记录」中开启高频监测（手表每日电量约多消耗 5%～8%，完全自选）。")
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)

                Button("知道了") {
                    onDismiss()
                }
                .buttonStyle(.holoPrimaryFullWidth)
                .padding(.top, 16)
                .accessibilityIdentifier("health.bodyLoad.tipClose")
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 28)
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: 24,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 24,
                    style: .continuous
                )
                .fill(Color.holoToolSurface)
                .ignoresSafeArea(edges: .bottom)
            )
            .overlay(alignment: .top) {
                HoloHairlineDivider()
            }
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
        .accessibilityAddTraits(.isModal)
    }
}
