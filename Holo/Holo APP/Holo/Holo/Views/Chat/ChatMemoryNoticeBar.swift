//
//  ChatMemoryNoticeBar.swift
//  Holo
//
//  记忆收件箱/使用回执提示条：占位于 Tab 栏与内容区之间，随内容排版不遮挡消息。
//

import SwiftUI

struct ChatMemoryNoticeBar: View {
    let snapshot: HoloMemoryInboxSnapshot?
    let memoryNotice: String?
    let onTapPrimary: () -> Void
    let onTapDismiss: () -> Void

    var body: some View {
        if let snapshot {
            HStack(spacing: HoloSpacing.xs) {
                Button(action: onTapPrimary) {
                    Label(snapshot.presentationText, systemImage: "brain.head.profile.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.holoToolText)
                }
                .buttonStyle(.plain)

                Button(action: onTapDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.holoToolTextSecondary)
                        .padding(5)
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.holoPrimary.opacity(0.2)))
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.bottom, 6)
            .transition(.move(edge: .top).combined(with: .opacity))
        } else if let notice = memoryNotice {
            Label(notice, systemImage: "brain.head.profile.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.holoToolText)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.holoPrimary.opacity(0.2)))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.bottom, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
