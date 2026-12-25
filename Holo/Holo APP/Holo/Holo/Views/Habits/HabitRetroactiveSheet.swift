//
//  HabitRetroactiveSheet.swift
//  Holo
//
//  习惯补签（找回断签）弹层
//  两态：日期选择（最近 7 天，仅漏卡日可选）→ 确认卡（🔥 恢复预览 + 额度提示）
//  规则：Plus 无限补签；免费每自然月 3 次，用尽时走付费墙，购买成功后自动完成本次补签
//

import SwiftUI
import CoreData

// MARK: - 弹层上下文

/// 补签/补记两种模式
/// - sign: 补签（找回断签），7 天窗口内系统判定的漏卡日（磁贴点阵/横幅/记录行入口）
/// - backfill: 补记（补录事实），不限窗口、用户自选日期（详情页入口）
enum HabitRetroactiveMode: Equatable {
    case sign
    case backfill
}

/// 补签弹层入参
/// - preselectedDay 非 nil（磁贴点阵/记录行入口）：跳过日期选择，直接进确认卡
/// - preselectedDay 为 nil（详情页横幅/长按菜单/补记入口）：先进日期选择
struct HabitRetroactiveSheetContext: Identifiable {
    let habit: Habit
    let preselectedDay: Date?
    var mode: HabitRetroactiveMode = .sign

    var id: NSManagedObjectID { habit.objectID }
    var isRenderable: Bool { habit.isRenderable }
}

// MARK: - 补签弹层

struct HabitRetroactiveSheet: View {

    let context: HabitRetroactiveSheetContext
    /// 完成后的轻提示由弹层内统一发出（全局 Toast，不受层级影响）
    var onFinished: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    /// 窗口内可补的日子（升序；仅补签模式使用）
    @State private var eligibleDays: [Date] = []
    /// 窗口内已补录的日子（升序；仅补签模式使用，点开可撤销）
    @State private var retroactiveDays: [Date] = []
    /// 当前选中的目标日（nil = 日期选择态）
    @State private var selectedDay: Date?
    /// 选中日是否为补录来的（true = 确认卡改为撤销卡）
    @State private var isSelectedDayRetroactive: Bool = false
    /// 打卡型连续天数恢复预览
    @State private var streakPreview: (before: Int, after: Int) = (0, 0)
    /// 测量类补签值
    @State private var inputValue: String = ""
    /// 补记模式日历选中值
    @State private var pickedDate: Date = Date()
    @State private var isSubmitting: Bool = false
    @FocusState private var isValueInputFocused: Bool

    @ObservedObject private var entitlement = HoloEntitlementState.shared

    private var habit: Habit { context.habit }
    private var mode: HabitRetroactiveMode { context.mode }

    private var isPickerMode: Bool { selectedDay == nil }

    /// 补记可选日期范围：习惯创建日 ~ 昨天（创建日与「今天」均按习惯结算时间：
    /// 结算前的凌晨，尚未结算的那一天还能直接打卡，不进补记范围）
    private var backfillRange: ClosedRange<Date>? {
        let calendar = Calendar.current
        let lower = habit.creationDay(calendar: calendar)
        let upper = calendar.date(byAdding: .day, value: -1, to: habit.currentDay(calendar: calendar))
        guard let upper, lower <= upper else { return nil }
        return lower...upper
    }

    var body: some View {
        NavigationStack {
            // 内容（尤其补记的整月日历）天然高于 medium 半屏，必须可滚动，
            // 否则 VStack 溢出绘制会把 chips 顶进导航栏造成重叠
            ScrollView {
                Group {
                    if isPickerMode {
                        pickerContent
                    } else if isSelectedDayRetroactive, let day = selectedDay {
                        undoContent(day)
                    } else {
                        confirmContent
                    }
                }
                .padding(HoloSpacing.lg)
                .frame(maxWidth: .infinity)
                // 弹层高度跟内容走：漏卡日多时不再卡在半屏、要上拉才看得到最底下的日子
                .holoContentFittedSheet(navigationBar: true)
            }
            .background(Color.holoBackground)
            .navigationTitle(mode == .backfill ? String(localized: "补录记录") : String(localized: "补录打卡"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（确认按钮显示条件与 disabled 条件同 iOS）
            .holoMacSheetHeader(mode == .backfill ? String(localized: "补录记录") : String(localized: "补录打卡")) {
                if !isPickerMode && !isSelectedDayRetroactive {
                    HoloMacSheetPrimaryButton(title: confirmTitle, isEnabled: !(isSubmitting || !canSubmit)) {
                        performRetroactive()
                    }
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundColor(.holoToolTextSecondary) }
                            .accessibilityLabel(Text("关闭"))
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !isPickerMode && !isSelectedDayRetroactive {
                        Button(confirmTitle) { performRetroactive() }
                            .font(.holoBody)
                            .foregroundColor(habit.habitColor)
                            .disabled(isSubmitting || !canSubmit)
                    }
                }
            }
            #endif
        }
        .onAppear {
            if mode == .sign {
                reloadSignDays()
                if let day = context.preselectedDay, eligibleDays.contains(Calendar.current.startOfDay(for: day)) {
                    selectDay(day)
                }
            } else if let range = backfillRange {
                // 默认落在昨天（不足则钳到范围上/下界）
                pickedDate = min(max(Date(), range.lowerBound), range.upperBound)
            }
        }
    }

    private func reloadSignDays() {
        eligibleDays = HabitRepository.shared.retroactiveEligibleDays(for: habit)
        retroactiveDays = HabitRepository.shared.retroactiveDaysInWindow(for: habit)
    }

    // MARK: - 撤销卡（选中的日子是补录来的）

    private func undoContent(_ day: Date) -> some View {
        VStack(spacing: HoloSpacing.lg) {
            habitHeader(subtitle: String(localized: "\(dayDisplayText(day, withYear: true)) · 这一天是补录的"))

            Button {
                selectedDay = nil
            } label: {
                Label("重选日期", systemImage: "calendar")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(habit.habitColor)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)

            Text("撤销后这一天回到未记录，补录用掉的次数会退回")
                .font(.holoTinyLabel)
                .foregroundColor(.holoTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                performUndo(day)
            } label: {
                Text("撤销这次补录")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                            .fill(Color.holoError)
                    )
            }
            .buttonStyle(.plain)
            .disabled(isSubmitting)
        }
    }

    // MARK: - 日期选择态

    @ViewBuilder
    private var pickerContent: some View {
        if mode == .backfill {
            backfillPickerContent
        } else {
            signPickerContent
        }
    }

    // MARK: - 日期选择态（补记：不限窗口）

    private var backfillPickerContent: some View {
        VStack(spacing: HoloSpacing.lg) {
            habitHeader(subtitle: String(localized: "选择要补录的日期 · 最早至习惯创建日"))

            if let range = backfillRange {
                // 快捷 chips：昨天/前天/大前天（创建日之后的才有）
                HStack(spacing: 8) {
                    ForEach(quickBackfillDays, id: \.self) { day in
                        quickDayChip(day)
                    }
                    Spacer()
                }

                DatePicker(
                    "选择日期",
                    selection: $pickedDate,
                    in: range,
                    displayedComponents: .date
                )
                .datePickerStyle(.graphical)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                        .fill(Color.holoCardBackground)
                )

                Spacer(minLength: 0)

                Button {
                    selectDay(pickedDate)
                } label: {
                    Text("下一步")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                                .fill(habit.habitColor)
                        )
                }
                .buttonStyle(.plain)

                Text("补录不限时间窗口 · 记录会带「补」标记，与当日实时打卡如实区分")
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // 习惯今天才创建：没有任何可补日期
                VStack(spacing: 8) {
                    Image(systemName: "calendar.badge.exclamationmark")
                        .font(.system(size: 30))
                        .foregroundColor(.holoTextSecondary)
                    Text("习惯创建于今天，暂无可补录的日期")
                        .font(.holoBody)
                        .foregroundColor(.holoTextSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// 昨天/前天/大前天（不早于创建日的；「今天」按习惯结算时间）
    private var quickBackfillDays: [Date] {
        let calendar = Calendar.current
        let today = habit.currentDay(calendar: calendar)
        let created = habit.creationDay(calendar: calendar)
        return (1...3).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today), day >= created else { return nil }
            return day
        }
    }

    private func quickDayChip(_ day: Date) -> some View {
        let isPicked = Calendar.current.isDate(pickedDate, inSameDayAs: day)
        return Button {
            pickedDate = day
        } label: {
            Text(dayAgoText(day))
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(isPicked ? .white : .holoTextPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    Capsule().fill(isPicked ? habit.habitColor : Color.holoCardBackground)
                )
                .overlay(
                    Capsule().stroke(isPicked ? habit.habitColor : Color.holoBorder, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 日期选择态（补签：7 天窗口漏卡日）

    private var signPickerContent: some View {
        VStack(spacing: HoloSpacing.lg) {
            habitHeader(subtitle: String(localized: "选择要补录的日期 · 仅最近 \(HabitRetroactivePolicy.lookbackDays) 天内"))

            if eligibleDays.isEmpty && retroactiveDays.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.seal")
                        .font(.system(size: 30))
                        .foregroundColor(.holoSuccess)
                    Text("最近 \(HabitRetroactivePolicy.lookbackDays) 天没有漏卡，无需补录")
                        .font(.holoBody)
                        .foregroundColor(.holoTextSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    // 倒序展示：离今天越近越靠前；已补录的日子排在漏卡日之后
                    ForEach(Array(eligibleDays.reversed()), id: \.self) { day in
                        dayRow(day)
                    }
                    ForEach(Array(retroactiveDays.reversed()), id: \.self) { day in
                        dayRow(day)
                    }
                }
            }

            Spacer(minLength: 0)

            Text(retroactiveDays.isEmpty
                 ? String(localized: "今天请直接打卡 · 超过 \(HabitRetroactivePolicy.lookbackDays) 天的日期无法补录")
                 : String(localized: "带「已补」的日子可以点开撤销 · 超过 \(HabitRetroactivePolicy.lookbackDays) 天的日期无法补录"))
                .font(.holoTinyLabel)
                .foregroundColor(.holoTextSecondary)
        }
    }

    private func dayRow(_ day: Date) -> some View {
        let isSelected = selectedDay == day
        let isRetroactive = retroactiveDays.contains(day)
        return Button {
            selectDay(day)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isRetroactive ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.system(size: 15))
                    .foregroundColor(isRetroactive ? .holoSuccess : habit.habitColor)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(HoloAnimation.quick, value: isRetroactive)

                Text(dayDisplayText(day))
                    .font(.holoBody)
                    .foregroundColor(.holoTextPrimary)

                Spacer()

                Text(isRetroactive ? String(localized: "已补") : String(localized: "漏卡"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(isRetroactive ? .holoSuccess : .holoToolError)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background((isRetroactive ? Color.holoSuccess : Color.holoError).opacity(0.1))
                    .clipShape(Capsule())

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.holoTextSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                    .fill(isSelected ? habit.habitColor.opacity(0.1) : Color.holoCardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                    .stroke(isSelected ? habit.habitColor.opacity(0.5) : Color.holoBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 确认卡态

    private var confirmContent: some View {
        VStack(spacing: HoloSpacing.lg) {
            if let day = selectedDay {
                habitHeader(subtitle: String(localized: "\(dayDisplayText(day, withYear: true)) · 补上后连续记录自动接回"))

                // 重选日期：回到日期选择态（补签/补记两模式通用）
                Button {
                    selectedDay = nil
                    streakPreview = (0, 0)
                } label: {
                    Label("重选日期", systemImage: "calendar")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(habit.habitColor)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if habit.isCheckInType {
                    streakEffectCard
                } else if !requiresQuantity {
                    Text("将为该日补 1 次记录")
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    retroactiveValueInput
                }

                quotaLine

                Spacer(minLength: 0)

                // 单行长串会折出「1 日重置」悬挂孤行，按语义拆两层
                VStack(alignment: .leading, spacing: 2) {
                    Text("补录的记录会带「补」标记，与当日实时打卡如实区分")
                        .font(.holoTinyLabel)
                        .foregroundColor(.holoTextSecondary)
                    Text("免费次数每月 1 日重置")
                        .font(.holoTinyLabel)
                        .foregroundColor(.holoTextPlaceholder)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // 主按钮（导航栏之外给一个大按钮，符合原型确认卡样式）
                Button {
                    performRetroactive()
                } label: {
                    Text(isSubmitting ? String(localized: "补录中…") : confirmTitle)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                                .fill(canSubmit ? habit.habitColor : habit.habitColor.opacity(0.35))
                        )
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting || !canSubmit)
            }
        }
    }

    private func habitHeader(subtitle: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                    .fill(habit.habitColor.opacity(0.12))
                    .frame(width: 46, height: 46)

                habit.iconImage(size: 22)
                    .foregroundColor(habit.habitColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(habit.name)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.holoTextPrimary)

                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.holoTextSecondary)
            }

            Spacer()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                .fill(Color.holoCardBackground)
        )
    }

    /// 打卡型：🔥 当前 → 补签后
    private var streakEffectCard: some View {
        HStack(spacing: 0) {
            streakItem(value: streakPreview.before, label: String(localized: "当前连续"))
            Image(systemName: "arrow.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.holoTextSecondary)
                .padding(.horizontal, 18)
            streakItem(value: streakPreview.after, label: String(localized: "补录后"), highlight: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                .fill(habit.habitColor.opacity(0.08))
        )
    }

    private func streakItem(value: Int, label: String, highlight: Bool = false) -> some View {
        VStack(spacing: 3) {
            Image(systemName: "flame.fill")
                .font(.system(size: 16))
                .foregroundColor(highlight ? habit.habitColor : .holoTextSecondary)
            Text("\(value)")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(highlight ? habit.habitColor : .holoTextPrimary)
            Text(label)
                .font(.system(size: 10))
                .foregroundColor(.holoTextSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// 测量类：补签数值输入
    private var retroactiveValueInput: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("输入当日数值\(habit.unitText.isEmpty ? "" : "（单位：\(habit.unitText)）")")
                .font(.system(size: 12))
                .foregroundColor(.holoTextSecondary)

            TextField("输入数值", text: $inputValue)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
                #if canImport(UIKit)
                .keyboardType(.decimalPad)
                #endif
                .focused($isValueInputFocused)
                .padding(12)
                .background(Color.holoCardBackground)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        }
    }

    /// 额度提示行：Plus 无限 / 免费剩余次数
    private var quotaLine: some View {
        HStack(spacing: 6) {
            if entitlement.isPlusActive {
                Image(systemName: "star.fill")
                    .font(.system(size: 10))
                    .foregroundColor(.holoPrimary)
                Text("Holo Plus · 无限补录")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.holoPrimary)
            } else {
                let remaining = HabitRetroactiveQuota.remaining()
                Text("本月免费补录")
                    .font(.system(size: 12))
                    .foregroundColor(.holoTextSecondary)
                HStack(spacing: 4) {
                    ForEach(0..<HabitRetroactivePolicy.freeMonthlyQuota, id: \.self) { index in
                        Circle()
                            .fill(index < remaining ? Color.holoSuccess : Color.holoBorder)
                            .frame(width: 7, height: 7)
                    }
                }
                Text("剩余 \(remaining) 次")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(remaining > 0 ? .holoTextPrimary : .holoError)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 动作

    private var confirmTitle: String {
        let verb = String(localized: "补录")
        if let day = selectedDay {
            return String(localized: "\(verb) \(shortDayText(day))")
        }
        return String(localized: "确认\(verb)")
    }

    private var requiresQuantity: Bool {
        guard let day = selectedDay, habit.isNumericType else { return false }
        return !habit.isCountType(on: day) || habit.prefersQuantityInput?.boolValue == true
    }

    private var canSubmit: Bool {
        guard let day = selectedDay else { return false }
        guard requiresQuantity else { return true }
        guard let value = Double(inputValue), value.isFinite else { return false }
        return habit.isCountType(on: day) ? value > 0 : value >= 0
    }

    private func selectDay(_ day: Date) {
        let dayStart = Calendar.current.startOfDay(for: day)
        selectedDay = dayStart
        isSelectedDayRetroactive = HabitRepository.shared.retroactiveRecord(for: habit, on: dayStart) != nil
        if habit.isCheckInType && !isSelectedDayRetroactive {
            streakPreview = HabitRepository.shared.simulateStreakAfterRetroactiveCheckIn(for: habit, on: dayStart)
        }
    }

    /// 撤销后停在日期选择态：这一天回到漏卡列表，已补列表同步刷新
    private func performUndo(_ day: Date) {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        do {
            if try HabitRepository.shared.undoRetroactiveCheckIn(for: habit, on: day) {
                HoloToastCenter.shared.show(String(localized: "已撤销 \(shortDayText(day)) 的补录"), type: .success)
                if mode == .sign { reloadSignDays() }
                onFinished?()
            }
        } catch {
            HoloToastCenter.shared.show(String(localized: "撤销失败，请重试"), type: .error)
        }
        selectedDay = nil
    }

    private func performRetroactive() {
        guard let day = selectedDay, !isSubmitting else { return }
        isSubmitting = true

        let value = Double(inputValue)
        do {
            let result = try HabitRepository.shared.retroactiveCheckIn(
                for: habit,
                on: day,
                value: value,
                note: nil,
                allowsFullHistory: mode == .backfill
            )
            switch result {
            case .success(let before, let after):
                let verb = String(localized: "补录")
                let toast = habit.isCheckInType && after > before
                    ? String(localized: "已\(verb) \(shortDayText(day)) · 连续恢复至 \(after) 天")
                    : String(localized: "已\(verb) \(shortDayText(day))")
                HoloToastCenter.shared.show(toast, type: .success)
                onFinished?()
                dismiss()
            case .alreadyCompleted:
                HoloToastCenter.shared.show(String(localized: "该日已有打卡记录，无需重复补"), type: .info)
                onFinished?()
                dismiss()
            case .invalidDate:
                let message = mode == .backfill
                    ? String(localized: "请选择今天之前的日期")
                    : String(localized: "仅支持补最近 \(HabitRetroactivePolicy.lookbackDays) 天内的日期")
                HoloToastCenter.shared.show(message, type: .warning)
                onFinished?()
                dismiss()
            case .requiresPlus:
                isSubmitting = false
                // 走统一付费墙；购买成功后自动完成本次补签（resume 续接原操作）
                HoloPlusActionCoordinator.shared.requirePlus(context: .habitRetroactiveCheckIn) {
                    await MainActor.run {
                        self.performRetroactive()
                    }
                }
            }
        } catch {
            isSubmitting = false
            HoloToastCenter.shared.show(String(localized: "补录失败，请重试"), type: .error)
        }
    }

    // MARK: - 日期格式化

    private func dayDisplayText(_ day: Date, withYear: Bool = false) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(withYear ? "yMMMdEEEE" : "MMMdEEEE")

        let today = habit.currentDay(calendar: calendar)
        let daysAgo = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        let agoText: String
        switch daysAgo {
        case 1: agoText = String(localized: " · 昨天")
        case 2: agoText = String(localized: " · 前天")
        case 3...: agoText = String(localized: " · \(daysAgo) 天前")
        default: agoText = ""
        }
        return formatter.string(from: day) + agoText
    }

    private func shortDayText(_ day: Date) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter.string(from: day)
    }

    /// 快捷 chips 文案：昨天 / 前天 / N 天前（相对习惯口径的今天）
    private func dayAgoText(_ day: Date) -> String {
        let calendar = Calendar.current
        let daysAgo = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: habit.currentDay(calendar: calendar)).day ?? 0
        switch daysAgo {
        case 1: return String(localized: "昨天")
        case 2: return String(localized: "前天")
        default: return String(localized: "\(daysAgo) 天前")
        }
    }
}
