//
//  GoalMetricLogSheet.swift
//  Holo
//
//  量化目标「记一笔」轻量录入（manual 源专用）
//  累积型记每次增量（自动累加）；达标型记当前水平（取最新一条算进度）
//

import SwiftUI

struct GoalMetricLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    let goal: Goal

    @State private var valueText = ""
    @State private var note = ""
    @State private var date = Date()
    @State private var isSaving = false
    @State private var saveError: String?
    @State private var showDismissAlert = false
    @FocusState private var isValueFocused: Bool

    private var unitText: String { goal.metricUnitText }

    private var isTargetKind: Bool { goal.goalKindEnum == .target }

    private var canSave: Bool {
        !isSaving && Double(valueText)?.isFinite == true
    }

    private var hasUnsavedChanges: Bool {
        !valueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func requestDismiss() {
        guard !isSaving else { return }
        if hasUnsavedChanges { showDismissAlert = true } else { dismiss() }
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.lg) {
                    // 数值
                    VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                        Text(isTargetKind ? String(localized: "当前值\(unitSuffix)") : String(localized: "本次数值\(unitSuffix)"))
                            .font(.holoLabel)
                            .foregroundColor(.holoToolTextSecondary)
                        TextField(isTargetKind ? String(localized: "如 72.5") : String(localized: "如 5"), text: $valueText)
                            #if canImport(UIKit)
                            .keyboardType(.decimalPad)
                            #endif
                            .focused($isValueFocused)
                            .font(.holoBody)
                            .foregroundColor(.holoToolText)
                            .padding(HoloSpacing.sm)
                            .background(Color.holoToolSurface)
                            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
                            .overlay(
                                RoundedRectangle(cornerRadius: HoloRadius.sm)
                                    .stroke(Color.holoToolBorder, lineWidth: 0.5)
                            )
                        Text(isTargetKind
                             ? String(localized: "记录当前水平，进度取最新一条计算")
                             : String(localized: "记录每次的量，会自动累加到目标进度"))
                            .font(.holoCaption)
                            .foregroundColor(.holoToolTextSecondary)
                    }

                    // 备注
                    VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                        Text("备注")
                            .font(.holoLabel)
                            .foregroundColor(.holoToolTextSecondary)
                        TextField("可选", text: $note, axis: .vertical)
                            .font(.holoBody)
                            .foregroundColor(.holoToolText)
                            .lineLimit(1...2)
                            .padding(HoloSpacing.sm)
                            .background(Color.holoToolSurface)
                            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
                            .overlay(
                                RoundedRectangle(cornerRadius: HoloRadius.sm)
                                    .stroke(Color.holoToolBorder, lineWidth: 0.5)
                            )
                    }

                    // 日期
                    VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                        Text("日期")
                            .font(.holoLabel)
                            .foregroundColor(.holoToolTextSecondary)
                        DatePicker(
                            "日期",
                            selection: $date,
                            in: (goal.baselineDate ?? goal.createdAt)...Date(),
                            displayedComponents: .date
                        )
                        .datePickerStyle(.compact)
                        .labelsHidden()
                    }
                }
                .padding(HoloSpacing.lg)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.holoToolBackground)
            .navigationTitle(isTargetKind ? String(localized: "记当前水平") : String(localized: "记一笔"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（✕ = 原「取消」走未保存确认，保存中不响应；「保存」仍在底部）
            .holoMacSheetHeader(
                isTargetKind ? String(localized: "记当前水平") : String(localized: "记一笔"),
                onClose: {
                    guard !isSaving else { return }
                    requestDismiss()
                }
            )
            #else
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { isValueFocused = false }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: requestDismiss)
                        .disabled(isSaving)
                }
            }
            #endif
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    isValueFocused = true
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    save()
                } label: {
                    Text(isSaving ? String(localized: "保存中") : String(localized: "保存"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(HoloActionStyle(role: .primary))
                .disabled(!canSave)
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.vertical, HoloSpacing.md)
                .background(Color.holoToolSurface)
                .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: -2)
            }
            .alert("保存失败", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
        .holoSheetShell()
        .interactiveDismissDisabled(hasUnsavedChanges || isSaving)
        .sheetDismissGuard(onAttempt: requestDismiss)
        .unsavedChangesAlert(isPresented: $showDismissAlert) { dismiss() }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var unitSuffix: String {
        unitText.isEmpty ? "" : "（\(unitText)）"
    }

    private func save() {
        guard !isSaving, let value = Double(valueText), value.isFinite else { return }
        isSaving = true
        DispatchQueue.main.async {
            do {
                _ = try GoalRepository.shared.addMetricLog(
                    for: goal,
                    value: value,
                    date: date,
                    note: note.isEmpty ? nil : note
                )
                GoalNotificationService.broadcastGoalDataChange()
                dismiss()
            } catch {
                isSaving = false
                saveError = error.localizedDescription
            }
        }
    }
}
