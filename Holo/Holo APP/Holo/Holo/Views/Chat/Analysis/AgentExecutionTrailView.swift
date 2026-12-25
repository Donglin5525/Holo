//
//  AgentExecutionTrailView.swift
//  Holo
//
//  Agent 步骤外显与真实阅读数据清单（2026-12-12 东林拍板方案 A：纸本编目脉络）。
//  - 默认无卡（Cardless by Default）：直接落在纸底上，以极细垂直导轨串联步骤；
//  - 运行中 / 中断态：实时展开步骤脉络与编目数据清单；
//  - 完成态：默认自动折叠成一行安静文字，点按平滑展开回看完整过程与读过的数据。
//

import SwiftUI

struct AgentExecutionTrailView: View {
    let trace: HoloAgentExecutionTrace
    var onStop: (() -> Void)? = nil
    var onRetry: (() -> Void)? = nil

    @State private var isExpanded: Bool = false
    @State private var pulsing: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        switch trace.outcome {
        case .completed:
            completedCollapsedSection
        case .running, .failed, .cancelled:
            expandedTrailSection(showHeader: true, showFooter: true)
        }
    }

    // MARK: - 完成态（默认自动折叠为一行，点击展开）

    private var completedCollapsedSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 7) {
                    ZStack {
                        Circle()
                            .fill(Color.holoSuccessLight)
                            .frame(width: 15, height: 15)
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color.holoToolSuccess)
                    }

                    Text(trace.collapsedSummaryText())
                        .font(.system(size: 12.5))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.65))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(trace.collapsedSummaryText()))
            .accessibilityHint(Text(isExpanded ? "点按收起执行过程" : "点按展开查看完整步骤与读取的数据"))

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 0.5)

            if isExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    if trace.kind == .quickQuery {
                        dataLedgerView(trace.dataSources)
                            .padding(.top, 8)
                            .padding(.bottom, 10)
                    } else {
                        expandedTrailSection(showHeader: false, showFooter: false)
                            .padding(.top, 10)
                            .padding(.bottom, 10)
                    }

                    Rectangle()
                        .fill(Color.holoToolBorder)
                        .frame(height: 0.5)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    // MARK: - 展开脉络（运行中 / 中断失败 / 展开回看）

    private func expandedTrailSection(showHeader: Bool, showFooter: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if showHeader {
                headerRow
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(trace.steps.enumerated()), id: \.element.id) { index, step in
                    stepRow(step: step, isLast: index == trace.steps.count - 1)
                }
            }

            if showFooter {
                footerRow
            }
        }
        .padding(.vertical, 2)
    }

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if trace.outcome == .running {
                Circle()
                    .fill(Color.holoToolAction)
                    .frame(width: 7, height: 7)
                    .opacity(pulsing ? 0.35 : 1.0)
                    .onAppear { syncPulse() }
                    .onDisappear { pulsing = false }
                    .onChange(of: scenePhase) { _, _ in syncPulse() }
                    .onChange(of: reduceMotion) { _, _ in syncPulse() }
            }

            Text(trace.activeHeadline)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(trace.outcome == .failed ? Color.holoToolError : Color.holoToolText)
                .lineLimit(2)

            Spacer(minLength: 8)

            if trace.outcome == .running {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    Text(trace.elapsedText(asOf: timeline.date))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
                }
            } else if let failedStep = trace.failedStepNumber, trace.outcome == .failed {
                Text("停在第 \(failedStep) 步")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
            }
        }
    }

    private func stepRow(step: HoloAgentTraceStep, isLast: Bool) -> some View {
        let isPending = step.state == .pending
        return HStack(alignment: .top, spacing: 9) {
            // 左侧导轨 + 节点
            VStack(spacing: 0) {
                stepNode(for: step.state)
                    .padding(.top, 4)

                if !isLast {
                    Rectangle()
                        .fill(Color.holoToolBorder)
                        .frame(width: 1)
                        .frame(maxHeight: .infinity)
                        .padding(.top, 3)
                }
            }
            .frame(width: 11)

            // 右侧步骤正文与编目数据清单
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(step.title)
                        .font(.system(size: 13, weight: step.state == .active || step.state == .failed ? .semibold : .regular))
                        .foregroundStyle(stepTitleColor(for: step.state))
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    if let dur = step.durationText() {
                        Text(dur)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary.opacity(0.72))
                    }
                }

                // 第 1 步（同步数据）下方紧跟纸本编目数据清单
                if step.id == "sync_data", !trace.dataSources.isEmpty, step.state != .pending {
                    dataLedgerView(trace.dataSources)
                        .padding(.top, 2)
                }

                // 步骤说明：当前执行中、失败态、或完成展开回看时展示
                if let detail = step.detail, !detail.isEmpty,
                   (step.state == .active || step.state == .failed || trace.outcome == .completed) {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, isLast ? 0 : 4)
        }
        .opacity(isPending ? 0.38 : 1.0)
    }

    @ViewBuilder
    private func stepNode(for state: HoloAgentTraceStep.TraceStepState) -> some View {
        switch state {
        case .done:
            ZStack {
                Circle()
                    .fill(Color.holoToolSuccess)
                    .frame(width: 9, height: 9)
                Circle()
                    .fill(Color.holoToolBackground)
                    .frame(width: 3, height: 3)
            }
        case .active:
            ZStack {
                Circle()
                    .fill(Color.holoToolAction.opacity(0.16))
                    .frame(width: 13, height: 13)
                Circle()
                    .fill(Color.holoToolBackground)
                    .frame(width: 9, height: 9)
                    .overlay(
                        Circle()
                            .stroke(Color.holoToolAction, lineWidth: 1.5)
                    )
            }
        case .failed:
            Circle()
                .fill(Color.holoToolError)
                .frame(width: 9, height: 9)
        case .pending:
            Circle()
                .fill(Color.holoToolBackground)
                .frame(width: 9, height: 9)
                .overlay(
                    Circle()
                        .stroke(Color.holoToolBorder, lineWidth: 1.5)
                )
        }
    }

    private func stepTitleColor(for state: HoloAgentTraceStep.TraceStepState) -> Color {
        switch state {
        case .done:
            return Color.holoToolTextSecondary
        case .active:
            return Color.holoToolText
        case .failed:
            return Color.holoToolError
        case .pending:
            return Color.holoToolTextSecondary
        }
    }

    // MARK: - 纸本编目数据清单

    private func dataLedgerView(_ sources: [HoloAgentReadDataSource]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(width: 1.5)

            VStack(alignment: .leading, spacing: 3.5) {
                ForEach(sources) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.displayName)
                            .font(.system(size: 11.5, weight: item.isMissing ? .regular : .medium))
                            .foregroundStyle(item.isMissing ? Color.holoToolTextSecondary.opacity(0.65) : Color.holoToolText)
                        Spacer(minLength: 6)
                        Text(item.metaText)
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary.opacity(item.isMissing ? 0.65 : 0.82))
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - 底部隐私说明与操作

    private var footerRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 0.5)

            HStack(alignment: .center, spacing: 10) {
                Text(footerHintText)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                if trace.outcome == .running, let onStop {
                    Button(action: onStop) {
                        Text("停止")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .overlay(
                                Capsule()
                                    .stroke(Color.holoToolBorder, lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("停止本次深度分析"))
                } else if (trace.outcome == .failed || trace.outcome == .cancelled), let onRetry {
                    Button(action: onRetry) {
                        Text("重新分析")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.holoToolAction)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .overlay(
                                Capsule()
                                    .stroke(Color.holoToolAction, lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("重新发起深度分析"))
                }
            }
        }
        .padding(.top, 2)
    }

    private var footerHintText: String {
        switch trace.outcome {
        case .running:
            return String(localized: "加密传输 · 仅本次分析，结束即删")
        case .failed:
            return trace.failureNote ?? String(localized: "本次临时数据已自动清理，未产生云端留存")
        case .cancelled:
            return String(localized: "已停止本次分析，云端无留存")
        case .completed:
            return ""
        }
    }

    private func syncPulse() {
        pulsing = false
        guard !reduceMotion, scenePhase == .active, trace.outcome == .running else { return }
        withAnimation(HoloAnimation.waitingPulse) {
            pulsing = true
        }
    }
}
