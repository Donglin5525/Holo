//
//  TaskRepeatDeleteOptions.swift
//  Holo
//
//  重复任务的删除选项卡（2026-12-22 功能完整性审计 TASK-001/002）。
//  重复规则同一时刻只挂在「当前这一期」上，直接删除会让整条重复静默终止——
//  任务详情与任务列表删除重复任务时统一先问清楚：仅跳过这一次 / 删除并结束重复。
//  做成独立 ViewModifier：两个宿主视图都贴着 View 限重红线，不往里内联。
//  宿主只管给出「待删的那一条」和两个动作；任务详情传托管对象、任务列表传值快照，泛型通吃。
//

import SwiftUI

struct TaskRepeatDeleteOptionsModifier<Target>: ViewModifier {
    /// 待删除的重复任务；非 nil 即弹出选项卡。操作卡点选后会先把这里清空再回调，
    /// 所以两个回调拿到的是弹出时就捕好的那一条，不依赖清空后的状态
    @Binding var presenting: Target?
    /// 无障碍标识前缀：入口不同取不同值，走查与测试据此区分
    let identifierPrefix: String
    /// 仅跳过这一次：生成下一期（保留重复）后删除当前期
    let onSkipOccurrence: (Target) -> Void
    /// 删除并结束重复：当前期进回收站，之后不再出现
    let onEndRepeat: (Target) -> Void

    func body(content: Content) -> some View {
        content.holoBottomActionSheet(
            isPresented: Binding(
                get: { presenting != nil },
                set: { if !$0 { presenting = nil } }
            ),
            title: String(localized: "这是一条重复任务"),
            message: String(localized: "只删除这一次，之后仍按重复规则继续；删除并结束重复后，以后不再出现。删除的内容会在「最近删除」里保留 30 天。"),
            presentation: {
                #if os(macOS)
                return .overlay
                #else
                return .sheet
                #endif
            }(),
            actions: {
                // 操作卡在弹出时求值一次：此刻 presenting 仍在，把目标捕进闭包
                guard let target = presenting else { return [] }
                return [
                    HoloBottomAction(
                        String(localized: "仅跳过这一次"),
                        accessibilityIdentifier: "\(identifierPrefix).skipOccurrence"
                    ) {
                        onSkipOccurrence(target)
                    },
                    HoloBottomAction(
                        String(localized: "删除并结束重复"),
                        role: .destructive,
                        accessibilityIdentifier: "\(identifierPrefix).endRepeat"
                    ) {
                        onEndRepeat(target)
                    }
                ]
            }
        )
    }
}

extension View {
    /// 重复任务删除二选一（底锚定操作卡，遵循已拍板的确认弹窗口径）
    func taskRepeatDeleteOptions<Target>(
        presenting: Binding<Target?>,
        identifierPrefix: String,
        onSkipOccurrence: @escaping (Target) -> Void,
        onEndRepeat: @escaping (Target) -> Void
    ) -> some View {
        modifier(TaskRepeatDeleteOptionsModifier(
            presenting: presenting,
            identifierPrefix: identifierPrefix,
            onSkipOccurrence: onSkipOccurrence,
            onEndRepeat: onEndRepeat
        ))
    }

    /// 任务列表的删除确认，iPhone 与 Mac 共用一个调用点：
    /// 普通任务沿用原系统确认框；重复任务改走底锚定二选一。
    /// 两个分支按「待删任务是否重复」互斥呈现，共用同一个 pending 状态。
    /// 收成一个调用点，是因为宿主 body 已贴近类型检查预算与 View 限重红线，不能再往里内联修饰符与闭包。
    func taskListDeleteConfirmation(
        pending: Binding<TaskRecordSnapshot?>,
        onSkipOccurrence: @escaping (TaskRecordSnapshot) -> Void,
        onEndRepeat: @escaping (TaskRecordSnapshot) -> Void
    ) -> some View {
        let pendingTarget = pending.wrappedValue
        return self
            .alert(
                String(localized: "确认删除任务"),
                isPresented: Binding(
                    get: { pending.wrappedValue.map { $0.repeatShortSummary == nil } ?? false },
                    set: { if !$0 { pending.wrappedValue = nil } }
                ),
                presenting: pendingTarget
            ) { target in
                Button(String(localized: "取消"), role: .cancel) {
                    pending.wrappedValue = nil
                }
                Button(String(localized: "删除"), role: .destructive) {
                    pending.wrappedValue = nil
                    onEndRepeat(target)
                }
            } message: { target in
                Text(String(localized: "确定要删除「\(target.title)」吗？删除后 30 天内可在「设置 → 最近删除」中恢复。"))
            }
            .taskRepeatDeleteOptions(
                presenting: Binding(
                    get: { pending.wrappedValue.flatMap { $0.repeatShortSummary != nil ? $0 : nil } },
                    set: { if $0 == nil { pending.wrappedValue = nil } }
                ),
                identifierPrefix: "taskList.delete",
                onSkipOccurrence: onSkipOccurrence,
                onEndRepeat: onEndRepeat
            )
    }
}
