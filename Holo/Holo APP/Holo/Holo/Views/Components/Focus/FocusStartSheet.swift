//
//  FocusStartSheet.swift
//  Holo
//
//  开始专注弹层：时长（预设 + 自定义）、休息、关联对象（习惯 / 任务 / 不关联）、意向（动态预览 + 缩略图）。
//  所有选项默认沿用上次（存在引擎里）；从习惯、任务进入时预填关联对象。
//

import SwiftUI

struct FocusStartSheet: View {
    @ObservedObject var engine: FocusEngine
    let initialBinding: FocusBinding
    let onStart: (FocusBinding) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var bindKind: FocusBindingKind
    @State private var selected: FocusBinding
    @State private var habits: [FocusBinding] = []
    @State private var tasks: [FocusBinding] = []

    init(engine: FocusEngine, initialBinding: FocusBinding, onStart: @escaping (FocusBinding) -> Void) {
        self.engine = engine
        self.initialBinding = initialBinding
        self.onStart = onStart
        _bindKind = State(initialValue: initialBinding.kind)
        _selected = State(initialValue: initialBinding)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text("开始专注")
                    .font(.holoEditorialSerifFixed(size: 22, bold: true))
                    .foregroundStyle(Color.holoToolText)
                    .padding(.bottom, 14)

                durationSection
                restSection
                bindSection
                themeSection

                Button {
                    onStart(bindKind == .none ? .none : selected)
                    dismiss()
                } label: {
                    Text("开始")
                }
                .buttonStyle(.holoPrimaryFullWidth)
                .padding(.top, 22)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 28)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear { FocusMotion.setCovered(true) }
        .onDisappear { FocusMotion.setCovered(false) }
        .task {
            habits = FocusIntegration.habitCandidates()
            tasks = FocusIntegration.taskCandidates()
        }
    }

    // MARK: 时长

    private var durationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            label("时长")
            FocusDurationDial(
                minutes: $engine.plannedMinutes,
                range: 1...180,
                presets: [15, 25, 45, 60, 90],
                showsEndTime: true
            )
        }
        .padding(.bottom, 16)
    }

    // MARK: 休息

    private var restSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            label("休息")
            FocusDurationDial(
                minutes: $engine.restMinutes,
                range: 0...30,
                presets: [0, 5, 10],
                zeroTitle: String(localized: "不休息")
            )
        }
        .padding(.bottom, 16)
    }

    // MARK: 关联

    private var bindSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            label("关联到")
            FocusSegmented(
                items: [(FocusBindingKind.habit, String(localized: "习惯")), (.task, String(localized: "任务")), (.none, String(localized: "不关联"))],
                selection: Binding(get: { bindKind }, set: { kind in
                    bindKind = kind
                    if selected.kind != kind { selected = .none }
                })
            )
            let list = bindKind == .habit ? habits : bindKind == .task ? tasks : []
            if bindKind == .none {
                Text("这一次不计入任何习惯或任务。")
                    .font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary).padding(.vertical, 6)
            } else if list.isEmpty {
                Text(bindKind == .habit ? String(localized: "还没有可关联的习惯") : String(localized: "没有进行中的任务"))
                    .font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary).padding(.vertical, 6)
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(list.prefix(6)), id: \.listID) { item in
                        row(item)
                    }
                }
            }
        }
        .padding(.bottom, 16)
    }

    private func row(_ item: FocusBinding) -> some View {
        let on = selected.isSameTarget(as: item)
        return Button { selected = item } label: {
            HStack {
                Text(item.title ?? "")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                Spacer()
                if on { Image(systemName: "checkmark").holoIconSize(.xs, weight: .semibold).foregroundStyle(Color.holoToolText) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(on ? Color.holoToolInset : Color.holoToolSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(on ? Color.holoToolText : Color.holoToolBorder, lineWidth: on ? 1 : 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: 意向

    private var themeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                label("意向")
                Text("选一个你喜欢的专注画面，点一下预览")
                    .font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
            }
            FocusLivePreview(theme: engine.theme, progress: 0.4, height: 132, cornerRadius: 18)
            FocusThemePicker(selection: $engine.theme)
            Text("\(engine.theme.displayName) · \(engine.theme.blurb)")
                .font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary)
                .frame(maxWidth: .infinity)
        }
    }

    private func label(_ key: LocalizedStringKey) -> some View {
        Text(key).font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary)
    }
}

/// 五款意向的缩略图选择行（开始页、弹层共用）
struct FocusThemePicker: View {
    @Binding var selection: FocusTheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(FocusTheme.allCases) { theme in
                Button { selection = theme } label: {
                    FocusThemeThumb(theme: theme, isSelected: selection == theme)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(theme.displayName)
                .accessibilityAddTraits(selection == theme ? .isSelected : [])
            }
        }
    }
}
