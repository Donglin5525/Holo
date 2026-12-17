//
//  AddHabitSheet.swift
//  Holo
//
//  新建/编辑习惯弹层（2026-12-02 方向 A「纸笺题头」重设计）：
//  遵循 Holo 反 AI 味减法红线——默认无卡、0.5pt 发丝线分层、一页一橙（仅底部主按钮用朱砂橙）。
//  首屏只保留「图标圆章 + 大号无框名字」与「下划线记录方式切换」，点图标原地滑出常用图标与色点；
//  描述、分组、频率、目标、提醒、坏习惯、每日结算时间与关联目标统一收进细线「更多设置」折叠区。
//

import SwiftUI
import Combine
import os.log

/// 新建习惯的预填草稿（空状态示例磁贴入口）
/// id 仅用于驱动 sheet(item:) 的展示；空草稿（默认值）= 普通新建
struct HabitPrefillDraft: Identifiable {
    let id = UUID()
    var name: String = ""
    var icon: String = "entity_check_circle"
    var color: String = HoloEntityPalette.inkBlue.lightHex
    var goalId: UUID? = nil
    var folderID: UUID? = nil
}

/// 新建 / 编辑习惯表单
struct AddHabitSheet: View {
    @Environment(\.onboardingTrace) var onboardingTrace

    private let logger = Logger(subsystem: "com.holo.app", category: "AddHabitSheet")

    // MARK: - Properties

    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 交互动效灰度开关（与系统 Reduce Motion 相与，同 HoloActionStyle 口径）
    @AppStorage(HoloMotionRollout.interactionKey) private var motionEnabled = true
    private var allowsMotion: Bool { motionEnabled && !reduceMotion }

    /// 保存完成回调
    var onSave: (() -> Void)?

    /// 新建习惯成功回调（带回真实 habitId、提醒类型与时刻，供新手引导 V6 记好页决定通知文案与修改时间）
    var onCreatedReminderInfo: ((UUID?, Bool, HabitReminderMode, (hour: Int, minute: Int)) -> Void)? = nil

    /// 编辑模式（传入已有习惯）
    var editingHabit: Habit? = nil

    /// 新建预填草稿（与编辑模式互斥：编辑优先）
    var prefill: HabitPrefillDraft? = nil

    // MARK: - 表单状态

    @State private var name: String = ""
    /// 习惯描述草稿（上限 Habit.descriptionLimit，输入时截断）
    @State private var habitDescription: String = ""
    @State private var selectedType: HabitType = .checkIn
    @State private var selectedIcon: String = "entity_check_circle"
    @State private var selectedColor: String = Self.quickColors[0]
    @State private var selectedFrequency: HabitFrequency = .daily
    @State private var targetCount: String = ""
    @State private var targetValue: String = ""
    @State private var unit: String = ""
    @State private var selectedAggregationType: HabitAggregationType = .sum
    @State private var prefersQuantityInput = true
    @State private var selectedFolderID: UUID?
    @State private var folders: [HabitFolderSummary] = []
    @State private var hasMeasurements = false
    @State private var isBadHabit = false

    // 打卡提醒（仅打卡型；solo 模式的时刻，默认 09:00）
    @State private var reminderMode: HabitReminderMode = .follow
    @State private var reminderTime: Date = Self.defaultReminderTime

    // 每日结算时间（整点；0 = 凌晨 0 点按自然日；结算前的打卡算前一天）
    @State private var dayEndHour: Int = 0

    // 抽屉 / 弹层交互状态
    @State private var expandedPalette: Bool = false
    @State private var expandedMoreSettings: Bool = false
    @State private var selectedDetent: PresentationDetent = .height(360)
    @State private var showIconPicker: Bool = false
    @State private var showGoalPicker: Bool = false
    @State private var isSaving: Bool = false
    @FocusState private var isNameFocused: Bool

    // 目标三态：目标关闭 = 编辑模式提交 clear，不能被误解释为「不更新」
    @State private var targetEnabled: Bool = false
    // 关联目标（真实 Goal 关系，非名称字符串）
    @State private var goalSelection: Goal? = nil
    @State private var initialGoalId: UUID? = nil

    // 保存失败：表单内错误 + 保留草稿重试
    @State private var saveErrorMessage: String? = nil
    /// 新增时「基础习惯已创建但目标关联失败」的续接草稿 ID（重试只补关联，不再新建）
    @State private var pendingGoalLinkHabitId: UUID? = nil

    // 未保存修改确认
    @State private var showDismissAlert: Bool = false

    private let repository = HabitRepository.shared

    /// 是否为编辑模式
    private var isEditing: Bool { editingHabit != nil }

    /// solo 模式默认时刻 09:00
    private static let defaultReminderTime: Date = {
        var comps = DateComponents()
        comps.hour = 9
        comps.minute = 0
        return Calendar.current.date(from: comps) ?? Date()
    }()

    /// 原地色板抽屉快捷图标（8 个精选常用线性资产；完整图标库走「全部图标 ›」）
    private static let quickIcons: [String] = [
        "entity_check_circle",
        "entity_sun",
        "finance_water",
        "finance_books",
        "finance_gym",
        "entity_moon_stars",
        "entity_hot_cup",
        "entity_heart"
    ]

    /// 原地色板抽屉快捷色（6 色精选纸本双模色；全量 12 色在完整图标选择器底部）
    private static let quickColors: [String] = [
        HoloEntityPalette.inkBlue.lightHex,
        HoloEntityPalette.terracotta.lightHex,
        HoloEntityPalette.moss.lightHex,
        HoloEntityPalette.celadon.lightHex,
        HoloEntityPalette.wheat.lightHex,
        HoloEntityPalette.vermilion.lightHex
    ]

    /// 数值档常用单位
    private static let commonUnitChips = ["次", "杯", "分钟", "kg"]

    /// 可选的结算整点：0（自然日）～12 点
    private static let dayEndHourOptions = Array(0...12)

    // MARK: - Body

    var body: some View {
        HoloSheetScaffold(
            title: isEditing ? String(localized: "编辑习惯") : String(localized: "新建习惯"),
            onClose: {
                if hasUnsavedChanges {
                    showDismissAlert = true
                } else {
                    dismiss()
                }
            },
            primaryTitle: isEditing ? String(localized: "保存修改") : String(localized: "创建习惯"),
            primaryAction: { saveHabit() },
            primaryDisabled: !canSave || isSaving,
            footerBackground: .holoToolBackground,
            footerShowsDivider: false
        ) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    // 1. 纸笺题头：图标圆章 + 大号无框名字
                    identityHeader

                    // 2. 原地滑出的图标与色点抽屉（点图标圆章切换）
                    if expandedPalette {
                        inlinePaletteDrawer
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    // 3. 记录方式：下划线标签切换（打卡 / 累计 / 测量）
                    methodTabBar

                    // 4. 数值/累计动态行（仅选中时出现）
                    if selectedType == .numeric {
                        unitChipsRow
                            .transition(.opacity)
                    }
                    if usesCumulativeMode {
                        quantityActionRow
                            .transition(.opacity)
                    }

                    // 编辑态切换记录方式的轻量预告
                    if let conversionText {
                        conversionBanner(conversionText)
                    }

                    // 5. 更多设置（默认收起，统一纸本细线列表）
                    moreSettingsRow

                    if expandedMoreSettings {
                        moreSettingsContent
                            .transition(.opacity)
                    }

                    // 保存失败：表单内显示原因，保留草稿可重试
                    if let saveErrorMessage {
                        errorBanner(saveErrorMessage)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onChange(of: name) { _, value in
            // 自动填入阅读示例不代表用户输入，直接保存仍按成功记录。
            if !value.isEmpty, value != prefill?.name { onboardingTrace?.record(.input) }
        }
        .onAppear { onboardingTrace?.record(.ready) }
        .onAppear {
            loadEditingData()
            reloadFolders()
        }
        .onReceive(NotificationCenter.default.publisher(for: .habitDataDidChange)) { _ in
            reloadFolders()
        }
        .sheet(isPresented: $showIconPicker) {
            UnifiedIconPickerSheet(currentIcon: selectedIcon, tint: Color(hex: selectedColor), onSelect: { selectedIcon = $0 }) {
                HabitIconColorFooter(selectedColor: $selectedColor)
            }
        }
        .sheet(isPresented: $showGoalPicker) {
            GoalPickerSheet(currentGoalId: goalSelection.renderable?.id) { goal in
                goalSelection = goal
            }
        }
        .swipeBackToDismiss {
            if hasUnsavedChanges {
                showDismissAlert = true
            } else {
                dismiss()
            }
        }
        .unsavedChangesAlert(isPresented: $showDismissAlert) {
            dismiss()
        }
        .interactiveDismissDisabled(hasUnsavedChanges)
        .sheetDismissGuard {
            if hasUnsavedChanges {
                showDismissAlert = true
            } else {
                dismiss()
            }
        }
        .presentationDetents([.height(360), .height(500), .large], selection: $selectedDetent)
    }

    // MARK: - 1. 纸笺题头（图标圆章 + 大号无框名字）

    private var identityHeader: some View {
        HStack(alignment: .center, spacing: 14) {
            Button {
                isNameFocused = false
                withAnimation(allowsMotion ? HoloAnimation.standard : nil) {
                    expandedPalette.toggle()
                }
                syncDetent()
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    ZStack {
                        Circle()
                            .fill(Color(hex: selectedColor).opacity(colorScheme == .dark ? 0.22 : 0.13))
                        if EmojiCatalog.isEmojiIcon(selectedIcon) {
                            Text(selectedIcon)
                                .font(.system(size: 22))
                        } else {
                            HabitPreviewIcon(icon: selectedIcon).iconImage(size: 21)
                                .foregroundStyle(Color(hex: selectedColor))
                        }
                    }
                    .frame(width: 48, height: 48)

                    Image(systemName: expandedPalette ? "checkmark" : "pencil")
                        .font(.system(size: 9, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.holoToolBackground))
                        .overlay(Circle().strokeBorder(Color.holoToolBorder, lineWidth: 0.75))
                        .offset(x: 2, y: 2)
                }
                .frame(width: 52, height: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            .accessibilityLabel(Text(String(localized: "图标与颜色")))
            .accessibilityIdentifier("habit.edit.iconBadge")

            VStack(alignment: .leading, spacing: 3) {
                TextField(String(localized: "习惯名称，如早起、喝水"), text: $name)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .tint(Color.holoToolAction)
                    .focused($isNameFocused)
                    .submitLabel(.done)
                    .accessibilityIdentifier("habit.edit.name")
                    .onAppear {
                        if editingHabit == nil && name.isEmpty {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                isNameFocused = true
                            }
                        }
                    }

                if name.isEmpty && !expandedPalette {
                    Text(String(localized: "点左侧图标可换样式与颜色"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.8))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
    }

    // MARK: - 2. 原地滑出的图标与颜色抽屉

    private var inlinePaletteDrawer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HoloHairlineDivider()

            // 常用图标横条
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.quickIcons, id: \.self) { iconName in
                        let isSelected = UnifiedIconCatalog.resolvedIconName(selectedIcon) == iconName
                        Button {
                            selectedIcon = iconName
                            HapticManager.selection()
                        } label: {
                            HabitPreviewIcon(icon: iconName).iconImage(size: 17)
                                .foregroundStyle(isSelected ? Color(hex: selectedColor) : Color.holoToolTextSecondary)
                                .frame(width: 36, height: 36)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(isSelected ? Color.holoToolInset : Color.clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(isSelected ? Color.holoToolBorder : Color.clear, lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(iconName))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.vertical, 2)
            }

            // 6 色快捷色点 + 全部图标入口
            HStack(spacing: 0) {
                HStack(spacing: 10) {
                    ForEach(Self.quickColors, id: \.self) { hex in
                        HabitQuickColorDot(color: hex, isSelected: selectedColor == hex, dotSize: 22, hitSize: 32) {
                            selectedColor = hex
                            HapticManager.selection()
                        }
                    }
                }

                Spacer(minLength: 8)

                Button {
                    showIconPicker = true
                } label: {
                    HStack(spacing: 3) {
                        Text(String(localized: "全部图标"))
                            .font(.system(size: 12.5, weight: .medium))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(minHeight: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("habit.edit.allIcons")
            }

            HoloHairlineDivider()
        }
        .padding(.bottom, 6)
    }

    // MARK: - 3. 记录方式（极简下划线标签）

    private var methodTabBar: some View {
        HStack(spacing: 24) {
            methodTabButton(title: String(localized: "打卡"), tag: 0)
            methodTabButton(title: String(localized: "累计"), tag: 1)
            methodTabButton(title: String(localized: "测量"), tag: 2)
            Spacer(minLength: 0)
        }
        .padding(.top, 10)
        .overlay(alignment: .bottom) {
            HoloHairlineDivider()
        }
        .accessibilityIdentifier("habit.edit.method")
    }

    private func methodTabButton(title: String, tag: Int) -> some View {
        let isSelected = recordMethodIndex.wrappedValue == tag
        return Button {
            recordMethodIndex.wrappedValue = tag
            HapticManager.selection()
            syncDetent()
        } label: {
            Text(title)
                .font(.system(size: 15, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.holoToolText : Color.holoToolTextSecondary)
                .padding(.vertical, 11)
                .overlay(alignment: .bottom) {
                    if isSelected {
                        Rectangle()
                            .fill(Color.holoToolText)
                            .frame(height: 2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("habit.edit.method.\(tag)")
    }

    /// 三档与存储类型的映射
    private var recordMethodIndex: Binding<Int> {
        Binding(
            get: {
                if selectedType == .checkIn { return 0 }
                return selectedAggregationType == .sum ? 1 : 2
            },
            set: { index in
                withAnimation(allowsMotion ? HoloAnimation.standard : nil) {
                    switch index {
                    case 0:
                        selectedType = .checkIn
                        selectedAggregationType = .sum
                    case 1:
                        selectedType = .numeric
                        selectedAggregationType = .sum
                    default:
                        selectedType = .numeric
                        selectedAggregationType = .latest
                    }
                }
            }
        )
    }

    private var usesCumulativeMode: Bool {
        selectedType == .numeric && selectedAggregationType == .sum
    }

    // MARK: - 4. 数值/累计动态行（无卡细线 + 暖墨选中）

    private var unitChipsRow: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    Text(String(localized: "单位"))
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .padding(.trailing, 4)

                    ForEach(Self.commonUnitChips, id: \.self) { candidate in
                        unitChip(candidate)
                    }

                    unitCustomField
                }
                .padding(.vertical, 12)
            }
            HoloHairlineDivider()
        }
    }

    private func unitChip(_ candidate: String) -> some View {
        let isSelected = unit == candidate
        return Button {
            unit = isSelected ? "" : candidate
            HapticManager.selection()
        } label: {
            Text(candidate)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.holoToolBackground : Color.holoToolTextSecondary)
                .padding(.horizontal, 12)
                .frame(minHeight: 30)
                .background(
                    Capsule().fill(isSelected ? Color.holoToolText : Color.clear)
                )
                .overlay(
                    Capsule().strokeBorder(isSelected ? Color.holoToolText : Color.holoToolBorder, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("habit.edit.unit.\(candidate)")
        .accessibilityLabel(Text(String(localized: "单位 \(candidate)")))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var unitCustomField: some View {
        let isCustom = !unit.isEmpty && !Self.commonUnitChips.contains(unit)
        return TextField(String(localized: "自定义"), text: Binding(
            get: { Self.commonUnitChips.contains(unit) ? "" : unit },
            set: { unit = $0 }
        ))
        .font(.system(size: 13, weight: isCustom ? .medium : .regular))
        .foregroundStyle(Color.holoToolText)
        .tint(Color.holoToolAction)
        .multilineTextAlignment(.center)
        .frame(width: 64)
        .padding(.horizontal, 8)
        .frame(minHeight: 30)
        .background(
            Capsule().fill(isCustom ? Color.holoToolInset : Color.clear)
        )
        .overlay(
            Capsule().strokeBorder(isCustom ? Color.holoToolText : Color.holoToolBorder, lineWidth: 0.75)
        )
        .accessibilityIdentifier("habit.edit.unit")
    }

    private var quantityActionRow: some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(localized: "列表点按时"))
                    .font(.system(size: 14.5))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                InkSegmentControl(
                    options: [
                        (label: String(localized: "输数量"), value: true),
                        (label: String(localized: "直接 +1"), value: false)
                    ],
                    selection: $prefersQuantityInput
                )
            }
            .frame(minHeight: 48)
            HoloHairlineDivider()
        }
    }

    // MARK: - 5. 更多设置（纸本细线折叠区）

    private var moreSettingsRow: some View {
        VStack(spacing: 0) {
            Button {
                isNameFocused = false
                withAnimation(allowsMotion ? HoloAnimation.standard : nil) {
                    expandedMoreSettings.toggle()
                }
                syncDetent()
            } label: {
                HStack(spacing: 8) {
                    Text(String(localized: "更多设置"))
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                    Spacer(minLength: 8)
                    Text(moreSettingsSummary)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .rotationEffect(.degrees(expandedMoreSettings ? 180 : 0))
                }
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("habit.edit.moreSettings")

            HoloHairlineDivider()
        }
        .padding(.top, 2)
    }

    private var moreSettingsContent: some View {
        VStack(spacing: 0) {
            // 描述（一句话动机）
            descriptionRow
            HoloHairlineDivider()

            // 分组（文件夹）
            folderRow
            HoloHairlineDivider()

            // 频率
            frequencyRow
            HoloHairlineDivider()

            // 设定目标
            targetRow
            HoloHairlineDivider()

            // 打卡提醒（仅打卡型）
            if selectedType == .checkIn {
                reminderRow
                HoloHairlineDivider()
            }

            // 坏习惯
            badHabitRow
            HoloHairlineDivider()

            // 每日结算时间
            dayEndRow
            HoloHairlineDivider()

            // 关联目标（末行无底线）
            goalLinkRow
        }
    }

    // MARK: - 更多设置 · 子行

    private var descriptionRow: some View {
        HStack(spacing: 10) {
            TextField(String(localized: "一句话，为什么开始（选填）"), text: $habitDescription)
                .font(.system(size: 14.5))
                .foregroundStyle(Color.holoToolText)
                .tint(Color.holoToolAction)
                .onChange(of: habitDescription) { _, newValue in
                    if newValue.count > Habit.descriptionLimit {
                        habitDescription = String(newValue.prefix(Habit.descriptionLimit))
                    }
                }
                .accessibilityIdentifier("habit.edit.description")

            Text(verbatim: "\(habitDescription.count)/\(Habit.descriptionLimit)")
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(Color.holoToolTextSecondary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 48)
    }

    private var folderRow: some View {
        HStack {
            Text(String(localized: "分组"))
                .font(.system(size: 14.5))
                .foregroundStyle(Color.holoToolText)
            Spacer()
            Picker(String(localized: "分组"), selection: $selectedFolderID) {
                Text(String(localized: "未分组")).tag(UUID?.none)
                ForEach(folders) { folder in
                    Text(folder.name).tag(Optional(folder.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .tint(selectedFolderID == nil ? Color.holoToolTextSecondary : Color.holoToolText)
            .accessibilityIdentifier("habit.edit.folder")
        }
        .frame(minHeight: 48)
    }

    private var frequencyRow: some View {
        HStack {
            Text(String(localized: "频率"))
                .font(.system(size: 14.5))
                .foregroundStyle(Color.holoToolText)
            Spacer()
            InkSegmentControl(
                options: HabitFrequency.allCases.map { ($0.displayName, $0) },
                selection: $selectedFrequency
            )
        }
        .frame(minHeight: 48)
    }

    private var targetRow: some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(localized: "设定目标"))
                    .font(.system(size: 14.5))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                // 暖墨纸感开关：系统开关刷文字色 tint 在深色模式下会与纯白滑块撞色
                Toggle("", isOn: $targetEnabled)
                    .labelsHidden()
                    .toggleStyle(.holoPaper)
                    .accessibilityLabel(Text(String(localized: "设定目标")))
                    .accessibilityIdentifier("habit.edit.targetToggle")
            }
            .frame(minHeight: 48)

            if !targetEnabled {
                if let habit = editingHabit,
                   habit.targetValueDouble != nil || habit.targetCountValue != nil {
                    Text(String(localized: "保存后将清除现有目标"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 10)
                }
            } else if selectedType == .checkIn {
                HStack(spacing: 8) {
                    Text(String(localized: "目标次数"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    TextField("1", text: $targetCount)
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(Color.holoToolText)
                        .tint(Color.holoToolAction)
                        #if canImport(UIKit)
                        .keyboardType(.numberPad)
                        #endif
                        .frame(width: 72)
                        .padding(.vertical, 4)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(Color.holoToolBorder).frame(height: 1)
                        }
                    Text(String(localized: "次 / \(selectedFrequency.displayName)"))
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .padding(.bottom, 12)
            } else {
                HStack(spacing: 8) {
                    Text(String(localized: "目标值"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    TextField("0", text: $targetValue)
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(Color.holoToolText)
                        .tint(Color.holoToolAction)
                        #if canImport(UIKit)
                        .keyboardType(.decimalPad)
                        #endif
                        .frame(width: 80)
                        .padding(.vertical, 4)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(Color.holoToolBorder).frame(height: 1)
                        }
                    if !unit.isEmpty {
                        Text(unit)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .animation(allowsMotion ? HoloAnimation.standard : nil, value: targetEnabled)
    }

    private var reminderRow: some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(localized: "打卡提醒"))
                    .font(.system(size: 14.5))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Picker(String(localized: "打卡提醒"), selection: $reminderMode) {
                    Text(String(localized: "跟随汇总")).tag(HabitReminderMode.follow)
                    Text(String(localized: "单独时间")).tag(HabitReminderMode.solo)
                    Text(String(localized: "不提醒")).tag(HabitReminderMode.none)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(reminderMode == .follow ? Color.holoToolTextSecondary : Color.holoToolText)
                .accessibilityIdentifier("habit.edit.reminder")
            }
            .frame(minHeight: 48)

            if reminderMode == .solo {
                HStack {
                    Text(String(localized: "提醒时间"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    DatePicker("", selection: $reminderTime, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .tint(Color.holoToolAction)
                }
                .padding(.bottom, 10)
            }
        }
        .animation(allowsMotion ? HoloAnimation.standard : nil, value: reminderMode)
    }

    private var badHabitRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(String(localized: "想减少的坏习惯"))
                    .font(.system(size: 14.5))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Toggle("", isOn: $isBadHabit)
                    .labelsHidden()
                    .tint(Color.holoError)
                    .scaleEffect(0.86, anchor: .trailing)
                    .accessibilityLabel(Text(String(localized: "这是坏习惯")))
            }
            .frame(minHeight: 48)

            if isBadHabit {
                Text(String(localized: "记录发生次数，超过目标会提醒你控制"))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.bottom, 10)
            }
        }
        .animation(allowsMotion ? HoloAnimation.standard : nil, value: isBadHabit)
    }

    private var dayEndRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(String(localized: "每日结算时间"))
                    .font(.system(size: 14.5))
                    .foregroundStyle(Color.holoToolText)
                Spacer(minLength: 8)
                Picker("", selection: $dayEndHour) {
                    ForEach(Self.dayEndHourOptions, id: \.self) { hour in
                        Text(hour == 0 ? String(localized: "0:00 自然日") : Self.dayEndText(hour))
                            .tag(hour)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(dayEndHour == 0 ? Color.holoToolTextSecondary : Color.holoToolText)
                .lineLimit(1)
                .accessibilityIdentifier("habit.edit.dayEnd")
            }
            .frame(minHeight: 48)

            if dayEndHour != 0 {
                Text(String(localized: "\(Self.dayEndText(dayEndHour)) 前的记录算前一天"))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.bottom, 10)
            }
        }
    }

    private var goalLinkRow: some View {
        HStack(spacing: 8) {
            Button {
                showGoalPicker = true
            } label: {
                HStack(spacing: 8) {
                    Text(String(localized: "关联目标"))
                        .font(.system(size: 14.5))
                        .foregroundStyle(Color.holoToolText)
                    Spacer(minLength: 8)
                    Text(goalSelection?.title ?? String(localized: "暂不关联"))
                        .font(.system(size: 14))
                        .foregroundStyle(goalSelection != nil ? Color.holoToolText : Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("habit.edit.goal")

            if goalSelection != nil {
                Button {
                    goalSelection = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(width: 28, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(String(localized: "清除关联目标")))
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.holoToolTextSecondary.opacity(0.65))
        }
    }

    // MARK: - 提示条（编辑转换预告 / 保存错误）

    private func conversionBanner(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(Color.holoToolTextSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.holoToolInset)
            )
            .padding(.top, 12)
    }

    private func errorBanner(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 13))
            .foregroundStyle(Color.holoToolError)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.holoError.opacity(0.08))
            )
            .padding(.top, 12)
    }

    // MARK: - 摘要与辅助文案

    private var moreSettingsSummary: String {
        var parts: [String] = [selectedFrequency.displayName]
        if targetEnabled {
            if selectedType == .checkIn, let tc = Int(targetCount), tc > 0 {
                parts.append(String(localized: "目标 \(tc) 次"))
            } else if selectedType == .numeric, !targetValue.isEmpty {
                parts.append(String(localized: "目标 \(targetValue)\(unit.isEmpty ? "" : " \(unit)")"))
            } else {
                parts.append(String(localized: "目标未设"))
            }
        }
        if selectedType == .checkIn {
            switch reminderMode {
            case .follow: parts.append(String(localized: "跟随汇总"))
            case .solo:
                let cal = Calendar.current
                let h = cal.component(.hour, from: reminderTime)
                let m = cal.component(.minute, from: reminderTime)
                parts.append(String(format: "%02d:%02d", h, m))
            case .none: parts.append(String(localized: "不提醒"))
            }
        }
        if isBadHabit {
            parts.append(String(localized: "坏习惯"))
        }
        if dayEndHour != 0 {
            parts.append(String(localized: "\(Self.dayEndText(dayEndHour)) 结算"))
        }
        if goalSelection != nil {
            parts.append(String(localized: "已关联目标"))
        }
        if selectedFolderID != nil, let folder = folders.first(where: { $0.id == selectedFolderID }) {
            parts.append(folder.name)
        }
        return parts.joined(separator: " · ")
    }

    private static func dayEndText(_ hour: Int) -> String {
        HabitDayAttribution.displayText(hour: hour, minute: 0)
    }

    private func originalQuantityPreference(_ habit: Habit) -> Bool {
        habit.prefersQuantityInput?.boolValue ?? (habit.isCheckInType || habit.configuredAggregationType == .latest)
    }

    private var conversionText: String? {
        guard let habit = editingHabit else { return nil }
        if usesCumulativeMode {
            let startDay: Date?
            if habit.isNumericType, habit.configuredAggregationType == .latest, hasMeasurements {
                startDay = habit.nextCumulativeDay(dayEndMinutes: dayEndHour * 60)
            } else {
                startDay = habit.cumulativeStartDay
            }
            if let startDay, startDay > habit.currentDay() {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "zh_CN")
                formatter.dateFormat = "M月d日"
                let dateText = formatter.string(from: startDay)
                return String(localized: "\(dateText) 起开始累计，之前仍按测量显示")
            }
        }
        if selectedType != habit.habitType || selectedAggregationType != habit.configuredAggregationType {
            return String(localized: "保存后会按新的记录方式显示，历史记录保留。")
        }
        return nil
    }

    private func syncDetent() {
        if expandedMoreSettings || (expandedPalette && selectedType == .numeric) {
            selectedDetent = .large
        } else if expandedPalette || selectedType == .numeric {
            selectedDetent = .height(500)
        } else {
            selectedDetent = .height(360)
        }
    }

    // MARK: - 未保存修改检测

    private var hasUnsavedChanges: Bool {
        if let habit = editingHabit {
            var changed = name != habit.name
                || Habit.normalizedDescription(habitDescription) != habit.habitDescription
                || selectedIcon != habit.icon
                || selectedColor != habit.color
                || selectedType.rawValue != habit.type
                || selectedAggregationType != habit.configuredAggregationType
                || selectedFrequency.rawValue != habit.frequency
                || selectedFolderID != habit.folderID
                || isBadHabit != habit.isBadHabit
                || (selectedType == .numeric && unit != (habit.unit ?? ""))
                || (usesCumulativeMode && prefersQuantityInput != originalQuantityPreference(habit))
                || dayEndHour != Int(habit.dayEndHour)

            if selectedType == .checkIn {
                let calendar = Calendar.current
                changed = changed
                    || reminderMode != habit.habitReminderMode
                    || calendar.component(.hour, from: reminderTime) != Int(habit.reminderHour)
                    || calendar.component(.minute, from: reminderTime) != Int(habit.reminderMinute)
            }
            let originalTargetExists = habit.targetValueDouble != nil || habit.targetCountValue != nil
            changed = changed
                || targetEnabled != originalTargetExists
                || goalSelection.renderable?.id != habit.goal.renderable?.id
            if targetEnabled, originalTargetExists {
                changed = changed
                    || (Int(targetCount) ?? habit.targetCountValue ?? -1) != (habit.targetCountValue ?? -1)
                    || (Double(targetValue) ?? habit.targetValueDouble ?? -1) != (habit.targetValueDouble ?? -1)
            }
            return changed
        } else {
            return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || Habit.normalizedDescription(habitDescription) != nil
        }
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - 数据加载与文件夹刷新

    private func reloadFolders() {
        guard !repository.shouldDeferSetup() else { return }
        do {
            folders = try repository.fetchFolderSummaries()
            if let selectedFolderID, !folders.contains(where: { $0.id == selectedFolderID }) {
                self.selectedFolderID = nil
            }
        } catch {
            logger.error("加载习惯文件夹失败: \(error)")
        }
    }

    private func loadEditingData() {
        if let habit = editingHabit {
            name = habit.name
            habitDescription = habit.habitDescription ?? ""
            selectedType = habit.habitType
            selectedIcon = habit.icon
            selectedColor = habit.color
            selectedFrequency = habit.habitFrequency
            selectedAggregationType = habit.configuredAggregationType
            prefersQuantityInput = originalQuantityPreference(habit)
            selectedFolderID = habit.folderID
            hasMeasurements = repository.hasRecordedMeasurement(for: habit)
            isBadHabit = habit.isBadHabit

            if let tc = habit.targetCountValue {
                targetCount = String(tc)
            }
            if let tv = habit.targetValueDouble {
                targetValue = habit.formatValue(tv)
            }
            if let u = habit.unit {
                unit = u
            }

            if habit.isCheckInType {
                reminderMode = habit.habitReminderMode
                var comps = DateComponents()
                comps.hour = Int(habit.reminderHour)
                comps.minute = Int(habit.reminderMinute)
                reminderTime = Calendar.current.date(from: comps) ?? Self.defaultReminderTime
            }
            dayEndHour = Int(habit.dayEndHour)

            targetEnabled = habit.targetValueDouble != nil || habit.targetCountValue != nil
            initialGoalId = habit.goal?.id
            goalSelection = habit.goal
            syncDetent()
        } else if let draft = prefill {
            name = draft.name
            selectedIcon = draft.icon
            selectedColor = draft.color
            selectedFolderID = draft.folderID
            if let goalId = draft.goalId {
                goalSelection = GoalRepository.shared.findGoal(by: goalId)
            }
        }
    }

    // MARK: - 保存习惯

    private func saveHabit() {
        guard canSave else { return }
        onboardingTrace?.record(.save)
        isSaving = true
        saveErrorMessage = nil

        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let tc = targetEnabled ? Int(targetCount) : nil
        let tv = targetEnabled ? Double(targetValue) : nil
        let trimmedUnit = unit.trimmingCharacters(in: .whitespacesAndNewlines)
        let u = trimmedUnit.isEmpty ? nil : trimmedUnit
        let badHabit = isBadHabit
        let calendar = Calendar.current
        let isCheckIn = selectedType == .checkIn
        let reminderTimeComponents = (
            hour: calendar.component(.hour, from: reminderTime),
            minute: calendar.component(.minute, from: reminderTime)
        )
        let dayEndTimeComponents = (hour: dayEndHour, minute: 0)

        if let habit = editingHabit {
            var payload = HabitEditPayload(
                name: trimmedName, icon: selectedIcon, color: selectedColor,
                type: selectedType, aggregationType: selectedAggregationType,
                frequency: selectedFrequency, isBadHabit: badHabit,
                reminderMode: isCheckIn ? reminderMode : .follow,
                reminderTime: reminderTimeComponents,
                dayEndTime: dayEndTimeComponents
            )
            if !targetEnabled {
                payload.targetCount = .clear
                payload.targetValue = .clear
            } else if selectedType == .checkIn {
                if let tc, tc > 0 {
                    payload.targetCount = .set(tc)
                } else if habit.targetCountValue != nil {
                    saveErrorMessage = String(localized: "目标次数需要大于 0；或关闭目标")
                    isSaving = false
                    return
                }
            } else {
                if let tv, tv > 0 {
                    payload.targetValue = .set(tv)
                } else if habit.targetValueDouble != nil || habit.targetCountValue != nil {
                    saveErrorMessage = String(localized: "目标值需要大于 0；或关闭目标")
                    isSaving = false
                    return
                }
            }
            payload.unit = isCheckIn ? .clear : (u.map { .set($0) } ?? .clear)
            if selectedFolderID != habit.folderID {
                payload.folderID = selectedFolderID.map { .set($0) } ?? .clear
            }
            if usesCumulativeMode {
                payload.prefersQuantityInput = .set(prefersQuantityInput)
            }
            payload.habitDescription = Habit.normalizedDescription(habitDescription).map { .set($0) } ?? .clear
            switch (initialGoalId, goalSelection.renderable?.id) {
            case (.none, .none): payload.goalId = .keep
            case (.some(let origin), .some(let now)) where origin == now: payload.goalId = .keep
            case (_, .some(let now)): payload.goalId = .set(now)
            case (.some, .none): payload.goalId = .clear
            }

            do {
                try repository.applyHabitEdits(habitId: habit.id, payload: payload)
                onSave?()
                dismiss()
                HapticManager.success()
            } catch {
                logger.error("编辑保存失败: \(error)")
                saveErrorMessage = String(localized: "这次没有保存成功，内容还在，可以重试")
                isSaving = false
            }
            return
        }

        do {
            var createdHabitId: UUID? = pendingGoalLinkHabitId
            if let pendingId = pendingGoalLinkHabitId {
                try linkGoal(habitId: pendingId)
                pendingGoalLinkHabitId = nil
            } else {
                let habit = try repository.createHabit(
                    name: trimmedName,
                    icon: selectedIcon,
                    color: selectedColor,
                    type: selectedType,
                    frequency: selectedFrequency,
                    targetCount: selectedType == .checkIn ? tc : nil,
                    targetValue: selectedType == .numeric ? tv : nil,
                    unit: selectedType == .numeric ? u : nil,
                    habitDescription: habitDescription,
                    aggregationType: selectedAggregationType,
                    isBadHabit: badHabit,
                    reminderMode: isCheckIn ? reminderMode : .follow,
                    reminderTime: reminderTimeComponents,
                    dayEndTime: dayEndTimeComponents,
                    folderID: selectedFolderID,
                    prefersQuantityInput: usesCumulativeMode ? prefersQuantityInput : nil
                )
                createdHabitId = habit.id
                if goalSelection != nil {
                    do {
                        try linkGoal(habitId: habit.id)
                    } catch {
                        pendingGoalLinkHabitId = habit.id
                        throw error
                    }
                }
            }
            onSave?()
            if editingHabit == nil {
                onCreatedReminderInfo?(createdHabitId, isCheckIn, reminderMode, reminderTimeComponents)
            }
            dismiss()
            HapticManager.success()
            // 建完习惯是用户最有理由同意提醒的时刻：满足条件才出说明页（只一次），同意后才弹系统询问
            NotificationPermissionCoordinator.shared.presentPrimerAfterHabitCreated(
                isCheckInHabit: isCheckIn,
                reminderMode: reminderMode,
                soloTime: reminderTimeComponents,
                habitId: createdHabitId
            )
        } catch {
            onboardingTrace?.record(.failed)
            logger.error("新增保存失败: \(error)")
            saveErrorMessage = pendingGoalLinkHabitId != nil
                ? String(localized: "习惯已创建，但目标关联没有成功；再点保存只补关联")
                : String(localized: "这次没有保存成功，内容还在，可以重试")
            isSaving = false
        }
    }

    private func linkGoal(habitId: UUID) throws {
        guard let goal = goalSelection else { return }
        guard let habit = repository.findHabit(by: habitId) else {
            throw HabitError.notFound
        }
        try GoalRepository.shared.linkHabit(habit, to: goal)
    }
}

// MARK: - 极简暖墨分段器（去泛橙、去白卡阴影）

private struct InkSegmentControl<OptionValue: Equatable>: View {
    let options: [(label: String, value: OptionValue)]
    @Binding var selection: OptionValue

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(HoloMotionRollout.interactionKey) private var motionEnabled = true

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isSelected = option.value == selection
                Button {
                    if motionEnabled && !reduceMotion {
                        withAnimation(HoloAnimation.quick) { selection = option.value }
                    } else {
                        selection = option.value
                    }
                    HapticManager.selection()
                } label: {
                    Text(option.label)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.holoToolBackground : Color.holoToolTextSecondary)
                        .padding(.horizontal, 11)
                        .frame(minHeight: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .fill(isSelected ? Color.holoToolText : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.holoToolInset)
        )
    }
}

// MARK: - 图标渲染适配器

private struct HabitPreviewIcon: HabitIconRenderable {
    let icon: String
    var isCustomIcon: Bool {
        UnifiedIconCatalog.isAssetIcon(icon)
    }
}

// MARK: - 色点（原地抽屉与图标选择器 footer 共用）

private struct HabitQuickColorDot: View {
    let color: String
    let isSelected: Bool
    var dotSize: CGFloat = 24
    var hitSize: CGFloat = 44
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(HoloMotionRollout.interactionKey) private var motionEnabled = true
    private var allowsMotion: Bool { motionEnabled && !reduceMotion }

    var body: some View {
        Button {
            if allowsMotion {
                withAnimation(HoloAnimation.snappy) { action() }
            } else {
                action()
            }
        } label: {
            ZStack {
                Circle()
                    .fill(HoloEntityPalette.color(forHex: color))
                    .frame(width: dotSize, height: dotSize)
                    .scaleEffect(isSelected ? 1.1 : 1)
                Circle()
                    .stroke(Color.holoToolText.opacity(isSelected ? 1.0 : 0), lineWidth: 1.75)
                    .frame(width: dotSize + 6, height: dotSize + 6)
            }
            .frame(width: hitSize, height: hitSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(String(localized: "颜色")))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - 选择器底部色点行

private struct HabitIconColorFooter: View {
    @Binding var selectedColor: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "颜色"))
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolTextSecondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(HabitColorPresets.colors, id: \.self) { color in
                        HabitQuickColorDot(color: color, isSelected: selectedColor == color) {
                            selectedColor = color
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.horizontal, HoloSpacing.md)
        .padding(.top, 10)
        .padding(.bottom, HoloSpacing.sm)
        .background(Color.holoToolBackground)
        .overlay(alignment: .top) {
            HoloHairlineDivider()
        }
    }
}

// MARK: - Preview

#Preview {
    AddHabitSheet()
}
