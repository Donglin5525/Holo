//
//  ReportReplayReaderView.swift
//  Holo
//
//  周期回放的全屏阅读版：报告 Tab 档案行进入。
//  内容复用聊天流的 PeriodReplayChatCard（不新造版式），外层只包全屏容器与返回栏。
//

import SwiftUI

struct ReportReplayReaderView: View {
    let message: ChatMessageViewData
    var onAskFollowUp: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    PeriodReplayChatCard(
                        message: message,
                        mode: .fullReader,
                        onSelectQuestion: { question in
                            dismiss()
                            onAskFollowUp?(question)
                        }
                    )
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 32)
            }
        }
        .background(Color.holoBackground.ignoresSafeArea())
        // 全屏页交互规则：边缘右滑返回（fullScreenCover 没有系统右滑返回）
        .holoEdgeSwipeBack { dismiss() }
    }

    private var topBar: some View {
        HoloPageHeader(title: String(localized: "周期回放"), style: .compact, onBack: { dismiss() })
    }
}
