//
//  AnniversaryLunarDatePicker.swift
//  Holo
//
//  新建/编辑纪念日 · 农历三列选择器（年 / 月·闰月 / 日）。
//  iOS 是系统滚轮（与 MonthYearPickerView 同款），Mac 回退原生下拉菜单；
//  卡片下方自带「过日子的两条规矩」提示（闰月 / 三十），调用处只需要一行。
//

import SwiftUI

struct AnniversaryLunarDatePicker: View {

    @Binding var date: Date   // 当天零点的公历日期，三列任一变化即回写
    var tint: Color           // 与公历日历盘同一个 tint

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 三列当前选中的农历日期（单一数据源，三列的 Binding 都读写它）
    @State private var selection: LunarDate

    /// 年列：可选农历年全程升序
    private let years = Array(ChineseLunarCalendar.minLunarYear...ChineseLunarCalendar.maxLunarYear)

    /// iOS 三列无缝贴满；Mac 三个下拉菜单之间留缝
    #if canImport(UIKit)
    private static let columnSpacing: CGFloat = 0
    #else
    private static let columnSpacing: CGFloat = HoloSpacing.sm
    #endif

    /// 月列的一格：正常月或闰月（闰月紧跟同号正常月之后）
    private struct AnniversaryLunarMonth: Hashable {
        let number: Int
        let isLeap: Bool
    }

    init(date: Binding<Date>, tint: Color) {
        _date = date
        self.tint = tint
        _selection = State(initialValue: Self.initialSelection(for: date.wrappedValue))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            pickerCard
            ruleHintList
        }
        .animation(HoloAnimation.resolved(HoloAnimation.standard, reduceMotion: reduceMotion), value: ruleHints)
        // 进入农历模式先对一次表：保证宿主的 date 与三列一致（组件随 isLunar 分支创建，每次进入都重新换算）
        .onAppear { commit(selection) }
    }

    // MARK: - 选择器卡（容器同公历日历盘）

    private var pickerCard: some View {
        HStack(spacing: Self.columnSpacing) {
            yearColumn
            monthColumn
            dayColumn
        }
        #if canImport(UIKit)
        .frame(height: 216)
        #else
        .padding(.horizontal, HoloSpacing.sm)
        #endif
        .padding(.horizontal, HoloSpacing.xs)
        .padding(.vertical, 6)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: HoloRadius.lg).stroke(Color.holoBorder, lineWidth: 1))
    }

    private var yearColumn: some View {
        column(String(localized: "农历年"), selection: yearBinding) {
            ForEach(years, id: \.self) { year in
                // 先转字符串再插值：key 落在已有的「%@年」
                Text(String(localized: "\(String(year))年")).tag(year)
            }
        }
    }

    private var monthColumn: some View {
        column(String(localized: "农历月"), selection: monthBinding) {
            ForEach(months, id: \.self) { month in
                // 行文案跟随界面语言：中文「八月 / 闰四月」，其他语言「8 / Leap 4」
                Text(ChineseLunarCalendar.lunarMonthText(
                    month: month.number, isLeap: month.isLeap, style: LunarTextStyle.current))
                    .tag(month)
            }
        }
    }

    private var dayColumn: some View {
        column(String(localized: "农历日"), selection: dayBinding) {
            ForEach(1...dayCount, id: \.self) { day in
                Text(ChineseLunarCalendar.lunarDayText(day: day, style: LunarTextStyle.current)).tag(day)
            }
        }
    }

    /// 一列：标题只给读屏（labelsHidden）；iOS 滚轮三等分，Mac 原生下拉菜单
    @ViewBuilder
    private func column<Content: View, Selection: Hashable>(
        _ title: String,
        selection: Binding<Selection>,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        Picker(title, selection: selection, content: content)
        #if canImport(UIKit)
        .pickerStyle(.wheel)
        #else
        .pickerStyle(.automatic)
        #endif
        .labelsHidden()
        .tint(tint)
        #if canImport(UIKit)
        .frame(maxWidth: .infinity)
        .clipped()
        #else
        .frame(maxWidth: .infinity, minHeight: HoloPaperMetrics.hitTarget)
        #endif
    }

    // MARK: - 三列数据源

    /// 月列：1…12 顺序排列，闰月紧跟同号正常月之后（如「四月、闰四月、五月」）
    private var months: [AnniversaryLunarMonth] {
        let leap = ChineseLunarCalendar.leapMonth(inLunarYear: selection.year)
        return (1...12).flatMap { number in
            [AnniversaryLunarMonth(number: number, isLeap: false)]
                + (leap == number ? [AnniversaryLunarMonth(number: number, isLeap: true)] : [])
        }
    }

    /// 日列：1…当月天数（小月不出「三十」）
    private var dayCount: Int {
        ChineseLunarCalendar.daysInLunarMonth(
            year: selection.year, month: selection.month, isLeap: selection.isLeapMonth) ?? 29
    }

    // MARK: - 联动（在 Binding 的 setter 里一次算出完整新值、一次性写回，不走 onChange 链）

    private var yearBinding: Binding<Int> {
        Binding(
            get: { selection.year },
            set: { year in
                HapticManager.selection()
                commit(Self.lunar(selection, inYear: year))
            })
    }

    private var monthBinding: Binding<AnniversaryLunarMonth> {
        Binding(
            get: { AnniversaryLunarMonth(number: selection.month, isLeap: selection.isLeapMonth) },
            set: { month in
                HapticManager.selection()
                commit(LunarDate(
                    year: selection.year, month: month.number, day: selection.day, isLeapMonth: month.isLeap))
            })
    }

    private var dayBinding: Binding<Int> {
        Binding(
            get: { selection.day },
            set: { day in
                HapticManager.selection()
                commit(LunarDate(
                    year: selection.year, month: selection.month, day: day, isLeapMonth: selection.isLeapMonth))
            })
    }

    /// 把 `next` 写成三列的新选中值：日超过当月天数就夹到月末（夹取不记忆），再回写宿主的 `date`
    private func commit(_ next: LunarDate) {
        let length = ChineseLunarCalendar.daysInLunarMonth(
            year: next.year, month: next.month, isLeap: next.isLeapMonth) ?? 29
        let day = min(next.day, length)
        guard let newDate = ChineseLunarCalendar.date(
            lunarYear: next.year, month: next.month, day: day, isLeapMonth: next.isLeapMonth)
        else { return }
        selection = LunarDate(year: next.year, month: next.month, day: day, isLeapMonth: next.isLeapMonth)
        date = newDate
    }

    /// 把 `lunar` 挪到农历年 `year`：月号不变；原选闰月而那一年闰的不是它，落回同号正常月
    private static func lunar(_ lunar: LunarDate, inYear year: Int) -> LunarDate {
        let keepsLeap = lunar.isLeapMonth && ChineseLunarCalendar.leapMonth(inLunarYear: year) == lunar.month
        return LunarDate(year: year, month: lunar.month, day: lunar.day, isLeapMonth: keepsLeap)
    }

    /// 进入农历模式时的三列：由当前 `date` 换算，年份夹进可选范围
    private static func initialSelection(for date: Date) -> LunarDate {
        let lunar = ChineseLunarCalendar.lunarDate(of: date)
        let year = min(max(lunar.year, ChineseLunarCalendar.minLunarYear), ChineseLunarCalendar.maxLunarYear)
        return self.lunar(lunar, inYear: year)
    }

    // MARK: - 过日子的两条规矩（闰月在上、三十在下；选到就出，不随「每年重复」变化）

    private var ruleHints: [String] {
        var hints: [String] = []
        if selection.isLeapMonth {
            hints.append(String(localized: "闰月不是年年有，以后按「\(ChineseLunarCalendar.lunarMonthText(month: selection.month, isLeap: false, style: LunarTextStyle.current))」过"))
        }
        if selection.day == 30 {
            hints.append(String(localized: "有的年份这个月没有三十，会按廿九过"))
        }
        return hints
    }

    @ViewBuilder
    private var ruleHintList: some View {
        if !ruleHints.isEmpty {
            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                ForEach(ruleHints, id: \.self) { hint in
                    HoloFootnote(text: hint)
                        .transition(.opacity)
                }
            }
        }
    }
}
