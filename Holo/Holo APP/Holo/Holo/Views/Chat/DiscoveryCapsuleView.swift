//
//  DiscoveryCapsuleView.swift
//  Holo
//
//  「一个发现」常驻行胶囊（2026-12-20 降噪去橙，对齐 QuickActionBar）：
//  统一纸底暖墨细描边，仅未读态保留 5pt 朱砂小圆点。
//

import SwiftUI
import Combine

struct DiscoveryCapsuleView: View {

    let state: DiscoveryPresentationState
    let onTap: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(DiscoverySettings.enabledKey) private var isEnabled = false
    @ObservedObject private var consent = HoloAIDataProcessingConsent.shared

    var body: some View {
        if isEnabled && consent.isGranted {
            capsule(viewed: !hasUnreadFinding)
        }
    }

    private var hasUnreadFinding: Bool {
        if case .available(_, viewed: false) = state { return true }
        return false
    }

    private func capsule(viewed: Bool) -> some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                Text("一个发现")
                    .font(.system(size: 12, weight: .medium))
                if !viewed {
                    Circle().fill(Color.holoToolAction).frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(Color.holoToolText)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(minHeight: 26)
            .background(Color.holoToolSurface, in: Capsule())
            .overlay {
                Capsule().strokeBorder(viewed ? Color.holoToolBorder : Color.holoToolAction.opacity(0.45), lineWidth: 0.5)
            }
            .contentShape(Capsule())
            // 与 QuickActionBar 同规矩：横向滚动时不让父级压缩
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chat.discovery.capsule")
        .accessibilityLabel(Text(viewed ? "一个发现" : "一个发现，今天有一条"))
        .accessibilityHint(Text("查看记录里的规律和整理状态"))
    }
}

// #Preview 已临时禁用（Xcode 26.2 隔离协议混淆崩溃规避，恢复见实施进度.md）
