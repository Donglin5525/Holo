//
//  GoalDraftReviewView.swift
//  Holo
//
//  目标草案确认看板：编辑、选择任务/习惯、授权、保存
//  使用 Holo 设计系统风格
//

import SwiftUI

/// 目标共创确认页附加上下文（§2.3 全字段确认）：成功证据可改、假设可删、里程碑展示
struct GoalWorkshopReviewContext {
    var session: GoalWorkshopSessionV1
    var successEvidence: String
    var assumptions: [String]
}

struct GoalDraftReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: GoalDraft
    @State private var allowAIContext = true
    @State private var showCancelConfirm = false
    @State private var isSaving = false
    @State private var saveErrorText: String?
    @State private var workshopSuccessEvidence: String
    @State private var workshopAssumptions: [String]
    @State private var deadlineDate: Date?
    /// 目标闭环 v2：结果来源 / 回顾 / 预算 / 期次 / 限制 的用户最终确认状态
    @State private var confirmation: GoalPlanConfirmation
    @State private var localCandidates: GoalWorkshopAuthorizedCandidates = .empty

    let workshopSession: GoalWorkshopSessionV1?
    let onCancel: () -> Void
    let onSaved: (GoalDraftSaveResult) -> Void

    init(
        draft: GoalDraft,
        workshopContext: GoalWorkshopReviewContext? = nil,
        onCancel: @escaping () -> Void,
        onSaved: @escaping (GoalDraftSaveResult) -> Void
    ) {
        _draft = State(initialValue: draft)
        _workshopSuccessEvidence = State(initialValue: workshopContext?.successEvidence ?? "")
        _workshopAssumptions = State(initialValue: workshopContext?.assumptions ?? [])
        _deadlineDate = State(initialValue: GoalWorkshopValidator.strictDayFormatter.date(from: draft.deadlineText ?? ""))
        let now = Date()
        if let session = workshopContext?.session, let plan = session.plan {
            _confirmation = State(initialValue: GoalPlanConfirmation.from(plan: plan, candidates: session.candidates, now: now))
        } else {
            _confirmation = State(initialValue: GoalPlanConfirmation.defaults(from: draft, successEvidence: workshopContext?.successEvidence ?? "", now: now))
        }
        self.workshopSession = workshopContext?.session
        self.onCancel = onCancel
        self.onSaved = onSaved
    }

    private var candidates: GoalWorkshopAuthorizedCandidates {
        workshopSession?.candidates ?? localCandidates
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: HoloSpacing.lg) {
                    goalInfoCard
                    if workshopSession == nil && confirmation.resultSource == nil {
                        quantitativeMetricCard
                    }
                    outcomeCard
                    if let workshopSession {
                        workshopCard(for: workshopSession)
                    }
                    if workshopSession != nil || confirmation.resultSource != nil {
                        GoalResultSourceConfirmCard(confirmation: $confirmation, draft: draft, candidates: candidates)
                    }
                    if !draft.missingInfoWarnings.isEmpty { warningsCard }
                    if !draft.tasks.isEmpty { tasksCard }
                    if !draft.habits.isEmpty { habitsCard }
                    if !confirmation.constraints.isEmpty || confirmation.budget != nil || !confirmation.fundSchedule.isEmpty {
                        GoalConstraintsConfirmCard(confirmation: $confirmation, draft: draft, candidates: candidates)
                    }
                    if workshopSession != nil {
                        GoalReviewCadenceConfirmCard(review: $confirmation.review)
                    }
                    aiContextCard
                    if let saveErrorText {
                        Label {
                            Text(saveErrorText).font(.holoCaption)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                        }
                        .foregroundColor(.holoToolError)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.top, HoloSpacing.md)
                .padding(.bottom, 100)
            }
            .background(Color.holoToolBackground)
            .navigationTitle("确认目标计划")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（✕ = 原「取消」走放弃确认，保存中不响应；右「保存」）
            .holoMacSheetHeader(String(localized: "确认目标计划"), onClose: {
                guard !isSaving else { return }
                requestCancel()
            }) {
                HoloMacSheetPrimaryButton(
                    title: isSaving ? String(localized: "保存中") : String(localized: "保存"),
                    isEnabled: !(isSaving || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                ) { save() }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: requestCancel)
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? String(localized: "保存中") : String(localized: "保存")) { save() }
                        .disabled(isSaving || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .fontWeight(.semibold)
                }
            }
            #endif
            .holoBottomConfirm(
                isPresented: $showCancelConfirm,
                title: String(localized: "放弃这次目标计划？"),
                message: String(localized: "未保存的目标计划会丢失。"),
                cancelTitle: String(localized: "继续编辑"),
                confirmTitle: String(localized: "放弃")
            ) {
                onCancel()
                dismiss()
            }
            .safeAreaInset(edge: .bottom) {
                bottomActions
            }
            .swipeBackToDismiss(isEnabled: !isSaving, onDismiss: requestCancel)
        }
        .holoSheetShell()
        .interactiveDismissDisabled(true)
        .sheetDismissGuard(onAttempt: requestCancel)
        .onAppear {
            if workshopSession == nil {
                localCandidates = GoalWorkshopCandidateBuilder.build()
            }
        }
    }

    /// 取消、下拉和边缘返回都经过同一确认，保存期间不退出。
    private func requestCancel() {
        guard !isSaving else { return }
        showCancelConfirm = true
    }

    // MARK: - Goal Info Card

    private var goalInfoCard: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            // Section header
            sectionHeader(icon: "target", title: String(localized: "目标信息"))

            CardDivider()

            // 标题
            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Text("标题")
                    .font(.holoLabel)
                    .foregroundColor(.holoToolTextSecondary)
                TextField("目标标题", text: $draft.title)
                    .font(.holoBody)
                    .foregroundColor(.holoToolText)
                    .padding(HoloSpacing.sm)
                    .background(Color.holoToolBackground)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
            }

            // 说明
            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Text("说明")
                    .font(.holoLabel)
                    .foregroundColor(.holoToolTextSecondary)
                TextField("目标说明（可选）", text: Binding(
                    get: { draft.summary ?? "" },
                    set: { draft.summary = $0 }
                ), axis: .vertical)
                .font(.holoCaption)
                .foregroundColor(.holoToolText)
                .lineLimit(2...4)
                .padding(HoloSpacing.sm)
                .background(Color.holoToolBackground)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
            }

            // 领域
            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Text("领域")
                    .font(.holoLabel)
                    .foregroundColor(.holoToolTextSecondary)
                Picker("领域", selection: $draft.domain) {
                    ForEach(GoalDomain.allCases) { domain in
                        HStack(spacing: 6) {
                            Image(systemName: domain.icon)
                            Text(domain.displayName)
                        }
                        .tag(domain)
                    }
                }
                .pickerStyle(.menu)
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.md)
                .stroke(Color.holoBorder, lineWidth: 1)
        )
        .shadow(color: HoloShadow.card, radius: 4, x: 0, y: 2)
    }

    // MARK: - Quantitative Metric Card（量化目标衡量指标确认与微调）

    private var quantitativeMetricCard: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            sectionHeader(icon: "chart.line.uptrend.xyaxis", title: String(localized: "衡量指标"))

            CardDivider()

            Picker("目标类型", selection: $draft.goalKind) {
                ForEach(GoalKind.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .pickerStyle(.segmented)

            Text(draft.goalKind.descriptor)
                .font(.holoCaption)
                .foregroundColor(.holoToolTextSecondary)

            if draft.isQuantitative {
                HStack(spacing: HoloSpacing.sm) {
                    if draft.goalKind == .target {
                        metricNumberField(
                            label: String(localized: "当前值"),
                            placeholder: "82",
                            value: $draft.metricBaselineValue
                        )
                    }
                    metricNumberField(
                        label: String(localized: "目标值"),
                        placeholder: "70",
                        value: $draft.metricTargetValue
                    )
                    VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                        Text("单位")
                            .font(.holoLabel)
                            .foregroundColor(.holoToolTextSecondary)
                        TextField("kg", text: Binding(
                            get: { draft.metricUnit ?? "" },
                            set: { draft.metricUnit = $0.isEmpty ? nil : $0 }
                        ))
                        .font(.holoCaption)
                        .foregroundColor(.holoToolText)
                        .padding(HoloSpacing.sm)
                        .background(Color.holoToolBackground)
                        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
                    }
                    .frame(width: 72)
                }
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .overlay(RoundedRectangle(cornerRadius: HoloRadius.md).stroke(Color.holoBorder, lineWidth: 1))
    }

    private func metricNumberField(
        label: String,
        placeholder: String,
        value: Binding<Double?>
    ) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            Text(label)
                .font(.holoLabel)
                .foregroundColor(.holoToolTextSecondary)
            TextField(placeholder, text: Binding(
                get: {
                    guard let v = value.wrappedValue else { return "" }
                    return v.rounded() == v ? String(Int(v)) : String(v)
                },
                set: { text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    value.wrappedValue = trimmed.isEmpty ? nil : Double(trimmed)
                }
            ))
            #if canImport(UIKit)
            .keyboardType(.decimalPad)
            #endif
            .font(.holoCaption)
            .foregroundColor(.holoToolText)
            .padding(HoloSpacing.sm)
            .background(Color.holoToolBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
        }
    }

    // MARK: - Outcome Card（期望结果/动机/期限——§1.2 缺口补齐）

    private var outcomeCard: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            sectionHeader(icon: "smallcircle.filled.circle", title: String(localized: "期望结果"))

            CardDivider()

            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Text("期望结果")
                    .font(.holoLabel)
                    .foregroundColor(.holoToolTextSecondary)
                TextField("达成后是什么样子（可选）", text: Binding(
                    get: { draft.desiredOutcome ?? "" },
                    set: { draft.desiredOutcome = $0.isEmpty ? nil : $0 }
                ), axis: .vertical)
                    .font(.holoCaption)
                    .lineLimit(1...3)
                    .padding(HoloSpacing.sm)
                    .background(Color.holoToolBackground)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
            }

            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Text("动机")
                    .font(.holoLabel)
                    .foregroundColor(.holoToolTextSecondary)
                TextField("为什么现在想做这件事（可选）", text: Binding(
                    get: { draft.motivation ?? "" },
                    set: { draft.motivation = $0.isEmpty ? nil : $0 }
                ), axis: .vertical)
                    .font(.holoCaption)
                    .lineLimit(1...3)
                    .padding(HoloSpacing.sm)
                    .background(Color.holoToolBackground)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
            }

            Toggle(isOn: Binding(
                get: { deadlineDate != nil },
                set: { deadlineDate = $0 ? Date() : nil }
            )) {
                Text("设置期限").font(.holoCaption)
            }
            .tint(.holoPrimary)

            if let deadlineDate {
                DatePicker("期限", selection: Binding(
                    get: { deadlineDate },
                    set: { self.deadlineDate = $0 }
                ), displayedComponents: .date)
                    .font(.holoCaption)
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .overlay(RoundedRectangle(cornerRadius: HoloRadius.md).stroke(Color.holoBorder, lineWidth: 1))
    }

    // MARK: - Workshop Card（成功证据/路径代价/假设/里程碑/第一步）

    private func workshopCard(for session: GoalWorkshopSessionV1) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            sectionHeader(icon: "checkmark.seal", title: String(localized: "怎么算成了"))

            CardDivider()

            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Text("成功证据（能观察到什么）")
                    .font(.holoLabel)
                    .foregroundColor(.holoToolTextSecondary)
                TextField("例如：连续四周在周会至少发言一次", text: $workshopSuccessEvidence, axis: .vertical)
                    .font(.holoCaption)
                    .lineLimit(1...3)
                    .padding(HoloSpacing.sm)
                    .background(Color.holoToolBackground)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
            }

            if let selectedRouteID = session.selectedRouteID,
               let route = session.routeOptions.first(where: { $0.id == selectedRouteID }) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("所选路径：\(route.title)")
                        .font(.holoCaption)
                        .foregroundColor(.holoToolText)
                    Text("这条路的代价：\(route.tradeoff)")
                        .font(.holoLabel)
                        .foregroundColor(.holoToolTextSecondary)
                }
            }

            if !workshopAssumptions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("关键假设（未确认信息，可删）")
                        .font(.holoLabel)
                        .foregroundColor(.holoToolTextSecondary)
                    ForEach(workshopAssumptions.indices, id: \.self) { index in
                        HStack {
                            Label {
                                Text(workshopAssumptions[index]).font(.holoLabel)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle")
                            }
                            Spacer()
                            Button {
                                workshopAssumptions.remove(at: index)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                        }
                        .foregroundColor(.holoToolTextSecondary)
                    }
                }
            }

            if let plan = session.plan {
                if !plan.milestones.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("里程碑").font(.holoLabel).foregroundColor(.holoToolTextSecondary)
                        ForEach(plan.milestones) { milestone in
                            HStack {
                                Image(systemName: "flag").font(.holoLabel)
                                Text(milestone.title).font(.holoLabel)
                                Spacer()
                                if let date = milestone.dateText {
                                    Text(date).font(.holoTinyLabel).foregroundColor(.holoToolTextSecondary)
                                }
                            }
                        }
                    }
                }
                if let first = plan.firstActionID,
                   let title = plan.draft.tasks.first(where: { $0.id == first })?.title
                   ?? plan.draft.habits.first(where: { $0.id == first })?.name {
                    Label {
                        Text("第一步：\(title)").font(.holoCaption)
                    } icon: {
                        Image(systemName: "shoe")
                    }
                }
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .overlay(RoundedRectangle(cornerRadius: HoloRadius.md).stroke(Color.holoBorder, lineWidth: 1))
    }

    // MARK: - Warnings Card（§1.2：missingInfoWarnings 必须展示）

    private var warningsCard: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            sectionHeader(icon: "exclamationmark.triangle", title: String(localized: "待补充信息"))
            CardDivider()
            ForEach(draft.missingInfoWarnings, id: \.self) { warning in
                Label {
                    Text(warning).font(.holoCaption).foregroundColor(.holoToolTextSecondary)
                } icon: {
                    Image(systemName: "info.circle")
                }
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .overlay(RoundedRectangle(cornerRadius: HoloRadius.md).stroke(Color.holoBorder, lineWidth: 1))
    }

    // MARK: - Tasks Card

    private var tasksCard: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            sectionHeader(
                icon: "checklist",
                title: String(localized: "任务"),
                badge: "\(draft.tasks.filter(\.isSelected).count)/\(draft.tasks.count)"
            )

            CardDivider()

            ForEach($draft.tasks) { $task in
                HStack(spacing: HoloSpacing.sm) {
                    Toggle("", isOn: $task.isSelected)
                        .labelsHidden()
                        .tint(.holoPrimary)

                    TextField("任务标题", text: $task.title)
                        .font(.holoCaption)
                        .foregroundColor(.holoToolText)
                        .strikethrough(!task.isSelected, color: .holoToolTextSecondary)
                }
                .padding(.vertical, HoloSpacing.xs)

                if task.id != draft.tasks.last?.id {
                    CardDivider()
                }
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.md)
                .stroke(Color.holoBorder, lineWidth: 1)
        )
        .shadow(color: HoloShadow.card, radius: 4, x: 0, y: 2)
    }

    // MARK: - Habits Card

    private var habitsCard: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            sectionHeader(
                icon: "flame",
                title: String(localized: "习惯"),
                badge: "\(draft.habits.filter(\.isSelected).count)/\(draft.habits.count)"
            )

            CardDivider()

            ForEach($draft.habits) { $habit in
                VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                    HStack(spacing: HoloSpacing.sm) {
                        Toggle("", isOn: $habit.isSelected)
                            .labelsHidden()
                            .tint(.holoPrimary)

                        TextField("习惯名称", text: $habit.name)
                            .font(.holoCaption)
                            .foregroundColor(.holoToolText)
                            .strikethrough(!habit.isSelected, color: .holoToolTextSecondary)
                    }

                    if habit.isSelected {
                        HStack(spacing: HoloSpacing.md) {
                            Picker("频率", selection: $habit.frequency) {
                                ForEach(HabitFrequency.allCases) { frequency in
                                    Text(frequency.displayName).tag(frequency.rawValue)
                                }
                            }
                            .pickerStyle(.menu)
                            .font(.holoLabel)

                            Stepper("目标 \(habit.targetCount ?? 1) 次", value: Binding(
                                get: { habit.targetCount ?? 1 },
                                set: { habit.targetCount = $0 }
                            ), in: 1...30)
                            .font(.holoLabel)
                        }
                        .foregroundColor(.holoToolTextSecondary)
                    }
                }
                .padding(.vertical, HoloSpacing.xs)

                if habit.id != draft.habits.last?.id {
                    CardDivider()
                }
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.md)
                .stroke(Color.holoBorder, lineWidth: 1)
        )
        .shadow(color: HoloShadow.card, radius: 4, x: 0, y: 2)
    }

    // MARK: - AI Context Card

    private var aiContextCard: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            sectionHeader(icon: "smallcircle.filled.circle", title: String(localized: "AI 上下文"))

            CardDivider()

            Toggle(isOn: $allowAIContext) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("允许 HoloAI 参考此目标")
                        .font(.holoCaption)
                        .foregroundColor(.holoToolText)
                    Text("HoloAI 会基于此目标给出更精准的建议")
                        .font(.holoLabel)
                        .foregroundColor(.holoToolTextSecondary)
                }
            }
            .tint(.holoPrimary)
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.md)
                .stroke(Color.holoBorder, lineWidth: 1)
        )
        .shadow(color: HoloShadow.card, radius: 4, x: 0, y: 2)
    }

    // MARK: - Bottom Actions

    private var bottomActions: some View {
        HStack(spacing: HoloSpacing.md) {
            Button {
                showCancelConfirm = true
            } label: {
                Text("取消")
                    .font(.holoBody)
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.holoToolSurface)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
                    .overlay(
                        RoundedRectangle(cornerRadius: HoloRadius.md)
                            .stroke(Color.holoBorder, lineWidth: 1)
                    )
            }

            Button {
                save()
            } label: {
                HStack(spacing: 6) {
                    if isSaving {
                        ProgressView()
                            .scaleEffect(0.8)
                            .tint(.white)
                    }
                    Text(isSaving ? String(localized: "保存中") : String(localized: "确认保存"))
                        .font(.holoBody)
                        .foregroundColor(.white)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    isSaving || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? Color.gray.opacity(0.3)
                        : Color.holoPrimary
                )
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
            }
            .disabled(isSaving || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, HoloSpacing.lg)
        .padding(.vertical, HoloSpacing.md)
        .background(Color.holoToolSurface)
        .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: -2)
    }

    // MARK: - Helpers

    private func sectionHeader(icon: String, title: String, badge: String? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundColor(.holoPrimary)
                .frame(width: 24, height: 24)

            Text(title)
                .font(.holoBody)
                .foregroundColor(.holoToolText)

            Spacer()

            if let badge {
                Text(badge)
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoPrimary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.holoPrimary.opacity(0.12))
                    .cornerRadius(4)
            }
        }
    }

    private func save() {
        guard !isSaving else { return }  // 双击确认防护
        // 完整校验通过才可点（标题之外，共创会话还需成功证据非空、日期可解析）
        if workshopSession != nil {
            guard !workshopSuccessEvidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                saveErrorText = "先填「成功证据」：达成后你能观察到什么。"
                return
            }
        }
        if let deadlineDate {
            draft.deadlineText = GoalWorkshopSessionV1.dayString(from: deadlineDate)
        } else {
            draft.deadlineText = nil
        }

        isSaving = true
        saveErrorText = nil
        var finalConfirmation = confirmation
        finalConfirmation.successCriteria = workshopSuccessEvidence.isEmpty
            ? finalConfirmation.successCriteria
            : workshopSuccessEvidence
        // 习惯来源没有落到任何真实/新建习惯上（含引用的新建习惯已在「习惯」卡被取消）→ 待补齐，
        // 计划照常建立；不让一个解析不出的引用进提交器
        if let source = finalConfirmation.resultSource,
           source.sourceType == .habit, source.sourceID == nil, !source.isPending {
            let draftStillSelected = finalConfirmation.resultSourceHabitDraftID.map { draftID in
                draft.habits.contains { $0.id == draftID && $0.isSelected }
            } ?? false
            if !draftStillSelected {
                finalConfirmation.resultSource?.isPending = true
                finalConfirmation.resultSourceHabitDraftID = nil
            }
        }
        Task { @MainActor in
            do {
                let result: GoalDraftSaveResult
                if let workshopSession {
                    let input = GoalWorkshopCommitInput(
                        session: workshopSession,
                        draft: draft,
                        successEvidence: workshopSuccessEvidence,
                        assumptions: workshopAssumptions,
                        allowAIContext: allowAIContext,
                        confirmation: finalConfirmation
                    )
                    let receipt = try await GoalWorkshopCommitService.shared.commitWorkshop(input)
                    guard let goal = GoalRepository.shared.findGoal(by: receipt.goalID) else {
                        throw GoalWorkshopCommitService.CommitError.saveFailed("保存后读取目标失败")
                    }
                    result = GoalDraftSaveResult(
                        goal: goal,
                        createdTaskCount: receipt.createdTaskCount,
                        createdHabitCount: receipt.createdHabitCount
                    )
                } else {
                    if let source = finalConfirmation.resultSource {
                        draft.metricTargetValue = source.targetValue
                        draft.metricBaselineValue = source.baselineValue
                        draft.metricUnit = source.unit
                        if source.targetValue != nil {
                            if source.baselineValue != nil || source.comparison == .trendDown || source.comparison == .stayBelow {
                                draft.goalKind = .target
                            } else if draft.goalKind == .process {
                                draft.goalKind = .cumulative
                            }
                        }
                        switch source.sourceType {
                        case .healthKit:
                            draft.metricSource = .healthKit
                            draft.healthMetricKind = source.healthMetricKind
                            draft.sourceHabitId = nil
                            draft.ledgerScope = nil
                        case .manual:
                            draft.metricSource = .manual
                            draft.sourceHabitId = nil
                            draft.ledgerScope = nil
                        case .habit:
                            draft.metricSource = .habit
                            draft.sourceHabitId = source.sourceID
                            draft.ledgerScope = nil
                        case .ledger:
                            draft.metricSource = .ledger
                            draft.sourceHabitId = nil
                            draft.ledgerScope = source.ledgerScope
                        }
                    }
                    result = try GoalRepository.shared.saveDraft(draft, allowAIContext: allowAIContext)
                }
                GoalNotificationService.broadcastGoalDataChange()
                onSaved(result)
                dismiss()
            } catch {
                // 失败必须显示具体可操作错误，不静默吞掉；草案保留可重试
                isSaving = false
                saveErrorText = Self.describeSaveError(error)
            }
        }
    }

    private static func describeSaveError(_ error: Error) -> String {
        if let commitError = error as? GoalWorkshopCommitService.CommitError {
            switch commitError {
            case .validation(let reason): return "没保存成功：\(reason)"
            case .saveFailed(let reason): return "没保存成功：\(reason)。内容还在，稍后再试一次。"
            case .sessionAlreadyApplied: return "这个目标已经保存过，不用重复保存。"
            case .budgetConflict: return "这个账户同周期已经有一份预算了。请在「限制」里选择复用现有预算，或先取消预算再保存。"
            }
        }
        if let validationError = error as? GoalWorkshopValidationError {
            return "没保存成功：日期或内容不合规（\(String(describing: validationError))）。"
        }
        return "没保存成功，内容还在，稍后再试一次。"
    }
}
