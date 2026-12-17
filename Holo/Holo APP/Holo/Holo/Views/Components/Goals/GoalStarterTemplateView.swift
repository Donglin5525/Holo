//
//  GoalStarterTemplateView.swift
//  Holo
//
//  常见目标一键起步（第二批 ②）：
//  1) GoalStarterTemplateGrid：放在新建目标表单顶部（5 个常见目标 + 自己写），下方手动表单与 AI 入口照旧
//  2) GoalStarterTemplateForm：点选一个常见目标后的精简确认视图，进度数据已自动连上，只填 1–3 个空
//

import OSLog
import SwiftUI

struct GoalStarterTemplateGrid: View {
    let onSelectTemplate: (GoalStarterTemplateKind) -> Void
    let onWriteOwn: () -> Void

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            Text(String(localized: "常见目标"))
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolTextSecondary)

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(GoalStarterTemplateKind.allCases) { kind in
                    tile(systemImage: kind.systemImage, title: kind.name, identifier: "goal-starter-\(kind.rawValue)") {
                        HapticManager.light()
                        onSelectTemplate(kind)
                    }
                }
                tile(systemImage: "square.and.pencil", title: String(localized: "自己写"), identifier: "goal-starter-custom") {
                    HapticManager.light()
                    onWriteOwn()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("goal-starter-grid")
    }

    private func tile(systemImage: String, title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Color.holoToolText)
                Text(title)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.holoToolBorder, lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

struct GoalStarterTemplateForm: View {
    @Environment(\.onboardingTrace) var onboardingTrace
    let kind: GoalStarterTemplateKind
    let hasActiveLedgerAccounts: Bool
    let onBack: () -> Void
    let onSaved: (GoalDraftSaveResult) -> Void

    @ObservedObject private var health = HealthRepository.shared
    @State private var matchedHabit: GoalStarterHabitMatch?
    @State private var targetText = ""
    @State private var selectedPreset: Double?
    @State private var savingName = String(localized: "旅行")
    @State private var customSavingName = ""
    @State private var usesCustomSavingName = false
    @State private var deadlineMonths: Int?
    @State private var useHealthKit = true
    @State private var isSaving = false
    @State private var errorText: String?

    private static let logger = Logger(subsystem: "com.holo.app", category: "GoalStarterTemplate")
    private static let savingPresets = [String(localized: "旅行"), String(localized: "应急金"), String(localized: "换电脑")]

    private var resolvedTarget: Double? {
        let trimmed = targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let value = Double(trimmed), value.isFinite, value > 0 {
            return value
        }
        return selectedPreset
    }

    private var resolvedSavingName: String {
        usesCustomSavingName ? customSavingName.trimmingCharacters(in: .whitespacesAndNewlines) : savingName
    }

    private var canSave: Bool {
        guard !isSaving, resolvedTarget != nil else { return false }
        if kind == .saveMoney {
            return hasActiveLedgerAccounts && !resolvedSavingName.isEmpty
        }
        return true
    }

    private var previewUnit: String? {
        matchedHabit?.unit ?? kind.unit
    }

    private var previewTitle: String {
        GoalStarterTemplateService.makeTitle(
            kind: kind,
            target: resolvedTarget,
            customName: resolvedSavingName,
            unit: previewUnit
        )
    }

    var body: some View {
        HoloSheetScaffold(
            title: String(localized: "新建目标"),
            onClose: onBack,
            primaryTitle: isSaving ? String(localized: "保存中") : String(localized: "创建目标"),
            primaryAction: { save() },
            primaryDisabled: !canSave,
            primaryHint: disabledHint,
            primaryIdentifier: "goal-starter-confirm"
        ) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    Button(action: onBack) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 13, weight: .semibold))
                            Text(String(localized: "换个常见目标"))
                                .holoText(.supporting)
                        }
                        .foregroundStyle(Color.holoToolAction)
                        .frame(minHeight: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("goal-starter-back")

                    HStack(spacing: 10) {
                        Image(systemName: kind.systemImage)
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(Color.holoToolText)
                        Text(previewTitle)
                            .holoText(.sectionTitle)
                            .foregroundStyle(Color.holoToolText)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(spacing: 0) {
                        sourceSummaryRow
                        if kind == .saveMoney {
                            HoloHairlineDivider()
                            savingNameField
                        }
                        HoloHairlineDivider()
                        targetValueField
                        if kind == .loseWeight || kind == .saveMoney {
                            HoloHairlineDivider()
                            deadlineField
                        }
                    }
                    .holoSurface(.independent)

                    if let footerNote {
                        Text(footerNote)
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    #if !os(macOS)
                    if kind.usesHealthKit {
                        healthControlRow
                    }
                    #endif

                    if let errorText {
                        Text(errorText)
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolWarning)
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, HoloSpacing.md)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onChange(of: targetText) { _, value in
            if !value.isEmpty { onboardingTrace?.record(.input) }
        }
        .onAppear(perform: loadDefaults)
    }

    private var disabledHint: String? {
        if kind == .saveMoney && !hasActiveLedgerAccounts {
            return String(localized: "请先在记账里建一个账户")
        }
        if kind == .saveMoney && resolvedSavingName.isEmpty {
            return String(localized: "先给这笔钱起个名字")
        }
        if resolvedTarget == nil {
            return String(localized: "请先填目标数值")
        }
        return nil
    }

    private var sourceSummaryRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "进度数据（已自动连上）"))
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
            Text(sourceDescription)
                .holoText(.body)
                .foregroundStyle(Color.holoToolText)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(HoloSpacing.md)
    }

    private var sourceDescription: String {
        switch kind {
        case .loseWeight:
            if let matchedHabit {
                if let latest = matchedHabit.latestValue {
                    let u = matchedHabit.unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? ""
                    return String(localized: "习惯 · \(matchedHabit.habitName)（最新 \(GoalMetricEvaluator.formatValue(latest))\(u)）")
                }
                return String(localized: "习惯 · \(matchedHabit.habitName)")
            }
            return String(localized: "习惯 · 体重（创建时自动新建）")
        case .saveMoney:
            return String(localized: "财务 · 全部账户余额增加（从今天起算）")
        case .reading:
            if let matchedHabit {
                return String(localized: "习惯 · \(matchedHabit.habitName)（按分钟累计）")
            }
            return String(localized: "习惯 · 阅读（创建时自动新建）")
        case .workout:
            return useHealthKit ? String(localized: "苹果健康 · 运动时长") : String(localized: "手动记录（分钟）")
        case .sleep:
            return useHealthKit ? String(localized: "苹果健康 · 最近 7 晚平均睡眠") : String(localized: "手动记录（小时）")
        }
    }

    private var savingNameField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "给它起个名字"))
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
            FlowLayout(spacing: 8) {
                ForEach(Self.savingPresets, id: \.self) { preset in
                    chip(preset, selected: !usesCustomSavingName && savingName == preset) {
                        savingName = preset
                        usesCustomSavingName = false
                    }
                }
                chip(String(localized: "自己写"), selected: usesCustomSavingName) {
                    usesCustomSavingName = true
                }
            }
            if usesCustomSavingName {
                TextField(String(localized: "比如：北海道旅行"), text: $customSavingName)
                    .holoText(.body)
                    .foregroundStyle(Color.holoToolText)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(HoloSpacing.md)
    }

    private var targetValueField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(targetPrompt)
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
            FlowLayout(spacing: 8) {
                ForEach(presetChoices, id: \.self) { value in
                    chip(presetLabel(value), selected: selectedPreset == value && targetText.isEmpty) {
                        selectedPreset = value
                        targetText = ""
                    }
                }
            }
            HStack(spacing: 8) {
                TextField(String(localized: "或直接输入数字"), text: $targetText)
                    #if canImport(UIKit)
                    .keyboardType(.decimalPad)
                    #endif
                    .holoText(.body)
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolText)
                    .accessibilityIdentifier("goal-starter-target-input")
                Text(previewUnit ?? kind.unit)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(HoloSpacing.md)
    }

    private var targetPrompt: String {
        switch kind {
        case .loseWeight: return String(localized: "降到多少 \(previewUnit ?? "kg")")
        case .saveMoney: return String(localized: "攒多少")
        case .reading: return String(localized: "每月多少\(previewUnit ?? String(localized: "分钟"))")
        case .workout: return String(localized: "每周多少分钟")
        case .sleep: return String(localized: "平均多少小时")
        }
    }

    private var presetChoices: [Double] {
        if kind == .loseWeight, let latest = matchedHabit?.latestValue, latest > 20 {
            return GoalSuggestionEngine.targetOptions(latest: latest, decreasing: true)
        }
        return kind.presetTargets
    }

    private func presetLabel(_ value: Double) -> String {
        if kind == .saveMoney { return GoalPaceCopy.money(value, roundUp: false) }
        return "\(GoalMetricEvaluator.formatValue(value)) \(previewUnit ?? kind.unit)"
    }

    private var deadlineField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "什么时候（可不设）"))
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
            let options: [(Int?, String)] = kind == .saveMoney
                ? [(6, String(localized: "半年后")), (12, String(localized: "一年后")), (nil, String(localized: "不设期限"))]
                : [(3, String(localized: "3 个月后")), (6, String(localized: "半年后")), (nil, String(localized: "不设期限"))]
            FlowLayout(spacing: 8) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    chip(option.1, selected: deadlineMonths == option.0) {
                        deadlineMonths = option.0
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(HoloSpacing.md)
    }

    private var footerNote: String? {
        switch kind {
        case .loseWeight:
            return matchedHabit == nil ? String(localized: "没有体重习惯时，将同时建一个「体重」习惯。") : nil
        case .saveMoney:
            return String(localized: "金额按全部账户余额的增加计算，以后可以改成某个账户。")
        case .reading:
            return matchedHabit == nil ? String(localized: "没有阅读习惯时，将同时建一个按分钟记录的「阅读」习惯。") : nil
        case .workout, .sleep:
            #if os(macOS)
            return String(localized: "可在目标详情中手动记录进度。")
            #else
            return String(localized: "第一次用会请求苹果健康授权；不授权就改用手动记录。")
            #endif
        }
    }

    @ViewBuilder
    private var healthControlRow: some View {
        HStack(spacing: 12) {
            if useHealthKit && health.dataSourceState != .connected && health.dataSourceState != .partiallyConnected {
                Button(String(localized: "授权苹果健康")) {
                    health.requestAuthorization()
                }
                .buttonStyle(.holoSecondary)
            }
            Button(useHealthKit ? String(localized: "改用手动记录") : String(localized: "改用苹果健康")) {
                useHealthKit.toggle()
            }
            .buttonStyle(.holoGhostInk)
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            HapticManager.light()
        } label: {
            Text(title)
                .holoText(.supporting)
                .monospacedDigit()
                .foregroundStyle(Color.holoToolText)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(selected ? Color.holoToolSurface : Color.holoToolInset, in: Capsule())
                .overlay(Capsule().stroke(selected ? Color.holoToolAction : .clear, lineWidth: 1.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func loadDefaults() {
        let repo = HabitRepository.shared
        repo.setup()
        switch kind {
        case .loseWeight:
            matchedHabit = GoalStarterTemplateService.matchWeightHabit(from: repo.activeHabits, context: repo.context)
            deadlineMonths = 3
        case .saveMoney:
            deadlineMonths = 12
        case .reading:
            matchedHabit = GoalStarterTemplateService.matchReadingHabit(from: repo.activeHabits)
        case .workout, .sleep:
            useHealthKit = true
        }
        selectedPreset = presetChoices.first
    }

    private func save() {
        guard let target = resolvedTarget else { return }
        onboardingTrace?.record(.save)
        isSaving = true
        errorText = nil
        do {
            let result = try GoalStarterTemplateService.buildDraftAndSave(
                kind: kind,
                target: target,
                customName: resolvedSavingName,
                deadlineMonths: deadlineMonths,
                matchedHabit: matchedHabit,
                useHealthKit: useHealthKit
            )
            HapticManager.success()
            onSaved(result)
        } catch {
            onboardingTrace?.record(.failed)
            Self.logger.error("常见目标一键创建失败: \(String(describing: error), privacy: .public)")
            isSaving = false
            errorText = String(localized: "没有创建成功，请稍后再试")
        }
    }
}
