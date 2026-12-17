//
//  FocusFlow.swift
//  Holo
//
//  「开始专注 → 专注中全屏 → 结算」整条流程的挂载点。
//  任何地方（专注页签、习惯行、任务详情）只要 `.focusFlow(request:)` 并设置 request，即可拉起开始弹层。
//

import SwiftUI

/// 开始专注请求：binding 为预填的关联对象（.none = 不预填）
struct FocusStartRequest: Identifiable {
    let id = UUID()
    var binding: FocusBinding
    /// true = 不弹开始弹层，直接按上次的设置开始（习惯行 ▶ 的「智能按钮」）；false = 打开弹层可调整
    var startsImmediately = false
    /// 可选预设分钟数（如任务破冰 5 分钟微动作）；nil 时沿用上次时长
    var suggestedMinutes: Int? = nil
}

extension Notification.Name {
    /// 请求回到专注中全屏页（细条、小组件点击等入口发出）
    static let focusOpenSessionRequested = Notification.Name("focusOpenSessionRequested")
}

private struct FocusFlowModifier: ViewModifier {
    @Binding var request: FocusStartRequest?
    /// 专注中全屏页是否在前台：宿主据此暂停自己的后台刷新（iCloud 导入、小组件等连锁会在专注动画期间抢主线程）
    var isSessionPresented: Binding<Bool>?
    @ObservedObject private var engine = FocusEngine.shared
    @State private var presentSession = false

    /// 只有「需要弹层」的请求才驱动 sheet
    private var sheetRequest: Binding<FocusStartRequest?> {
        Binding(
            get: { request.flatMap { $0.startsImmediately ? nil : $0 } },
            set: { if $0 == nil { request = nil } }
        )
    }

    private var sessionBinding: Binding<Bool> {
        Binding(get: { presentSession && engine.stage != .idle }, set: { presentSession = $0 })
    }

    @ViewBuilder private var sessionPresenter: some View {
        #if os(macOS)
        Color.clear.sheet(isPresented: sessionBinding) {
            FocusSessionView(engine: engine) { presentSession = false }
                .frame(minWidth: 420, minHeight: 640)
        }
        #else
        Color.clear.fullScreenCover(isPresented: sessionBinding) {
            FocusSessionView(engine: engine) { presentSession = false }
        }
        #endif
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: sheetRequest) { r in
                FocusStartSheet(engine: engine, initialBinding: r.binding) { binding in
                    engine.start(binding: binding)
                    presentSession = true
                }
                .onAppear {
                    if let minutes = r.suggestedMinutes, minutes > 0 {
                        engine.plannedMinutes = minutes
                    }
                }
            }
            // 「直接开始」请求不走弹层：消费掉请求，按上次设置开始并进入专注页；已有专注在进行则回到它
            .onChange(of: request?.id) { _, _ in
                guard let r = request, r.startsImmediately else { return }
                request = nil
                if engine.isActive {
                    presentSession = true
                } else {
                    if let minutes = r.suggestedMinutes, minutes > 0 {
                        engine.plannedMinutes = minutes
                    }
                    engine.start(binding: r.binding)
                    presentSession = true
                }
            }
            // 全屏覆盖层挂在独立节点上，避免与 sheet 同节点互相吞（macOS 没有 fullScreenCover，用 sheet）
            .background(sessionPresenter)
            .onChange(of: presentSession && engine.stage != .idle) { _, up in
                isSessionPresented?.wrappedValue = up
            }
            .onReceive(NotificationCenter.default.publisher(for: .focusOpenSessionRequested)) { _ in
                if engine.stage != .idle { presentSession = true }
            }
            // 收起后专注自然结束（退后台期间到点）：回到前台自动拉起结算
            .onReceive(engine.$stage) { stage in
                switch stage {
                case .focusFinished, .restFinished: presentSession = true
                default: break
                }
            }
    }
}

extension View {
    func focusFlow(request: Binding<FocusStartRequest?>, isSessionPresented: Binding<Bool>? = nil) -> some View {
        modifier(FocusFlowModifier(request: request, isSessionPresented: isSessionPresented))
    }
}

// MARK: - 专注中细条（回到专注页）

/// 专注进行中时，在习惯模块底栏上方显示的墨色细条：点一下回到专注全屏页。
struct FocusActiveStrip: View {
    @ObservedObject private var engine = FocusEngine.shared

    var body: some View {
        if let state = engine.timerState {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                Button {
                    NotificationCenter.default.post(name: .focusOpenSessionRequested, object: nil)
                } label: {
                    HStack(spacing: 8) {
                        Circle().fill(state.kind == .focus ? Color.holoPrimary : Color.holoInfo).frame(width: 6, height: 6)
                        Text(state.kind == .focus ? String(localized: "专注中") : String(localized: "休息中"))
                        Text(FocusFormat.clock(seconds: FocusTimerCore.remainingSeconds(state, now: timeline.date)))
                            .font(.holoHeroNumber(size: 13))
                            .monospacedDigit()
                        Text("· \(state.binding.title ?? state.theme.unitName)")
                            .lineLimit(1)
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolBackground)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.holoToolText))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .accessibilityLabel(String(localized: "回到专注"))
            }
        }
    }
}
