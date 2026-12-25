//
//  ThoughtFilterSheetView.swift
//  Holo
//
//  观点模块 - 筛选面板
//  支持日期范围等筛选
//

import SwiftUI

// MARK: - ThoughtFilterSheetView

/// 筛选面板视图
struct ThoughtFilterSheetView: View {

    // MARK: - Properties

    @Environment(\.dismiss) var dismiss
    let onApplyFilters: (ThoughtFilters) -> Void

    /// 打开面板时带入的当前条件（flomo 改版批3：面板要能看到并修改已选条件，而不是每次从空白开始）
    var initialFilters: ThoughtFilters? = nil

    /// 当前筛选条件
    @State private var startDate: Date? = nil
    @State private var endDate: Date? = nil
    /// P1（FR-10）：整理状态筛选
    @State private var organizationState: OrganizationStateFilter? = nil

    /// 展开状态
    @State private var expandedSection: FilterSection? = .dateRange

    init(initialFilters: ThoughtFilters? = nil,
         onApplyFilters: @escaping (ThoughtFilters) -> Void) {
        self.initialFilters = initialFilters
        self.onApplyFilters = onApplyFilters
        _startDate = State(initialValue: initialFilters?.startDate)
        _endDate = State(initialValue: initialFilters?.endDate)
        _organizationState = State(initialValue: initialFilters?.organizationState)
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 筛选内容
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        // 日期范围筛选
                        dateRangeFilterSection

                        // 整理状态筛选
                        organizationStateFilterSection
                    }
                    .padding(.horizontal, ThoughtLayout.pageInset)
                    .padding(.top, HoloSpacing.md)
                }

                Divider()

                // 底部按钮
                bottomButtons
            }
            .background(Color.holoBackground)
            .navigationTitle("筛选")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: HoloToolbarPlacement.navTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .foregroundColor(.holoPrimary)
                }
            }
        }
    }

    // MARK: - 日期范围筛选

    private var dateRangeFilterSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 标题
            HStack {
                Text("日期范围")
                    .font(ThoughtLayout.metadata)
                    .foregroundColor(.holoTextSecondary)

                Spacer()

                if startDate != nil || endDate != nil {
                    Button("清除") {
                        startDate = nil
                        endDate = nil
                    }
                    .font(ThoughtLayout.metadata)
                    .foregroundColor(.holoPrimary)
                }

                Button {
                    withAnimation(HoloAnimation.standard) {
                        expandedSection = expandedSection == .dateRange ? nil : .dateRange
                    }
                } label: {
                    Image(systemName: expandedSection == .dateRange ? "chevron.up" : "chevron.down")
                        .font(.system(size: 14))
                        .foregroundColor(.holoTextSecondary)
                }
            }

            // 日期选择器
            if expandedSection == .dateRange {
                VStack(spacing: 12) {
                    // 开始日期
                    datePickerRow(title: String(localized: "开始日期"), date: $startDate)

                    // 结束日期
                    datePickerRow(title: String(localized: "结束日期"), date: $endDate)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(16)
        .background(Color.holoCardBackground)
        .cornerRadius(HoloRadius.lg)
    }

    private func datePickerRow(title: String, date: Binding<Date?>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(ThoughtLayout.secondary)
                .foregroundColor(.holoTextSecondary)

            DatePicker(
                "",
                selection: Binding(
                    get: { date.wrappedValue ?? Date() },
                    set: { date.wrappedValue = $0 }
                ),
                displayedComponents: .date
            )
            .environment(\.locale, SeedLanguage.current.displayLocale)
            .labelsHidden()
        }
    }

    // MARK: - 整理状态筛选（P1 FR-10）

    private var organizationStateFilterSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("整理状态")
                    .font(ThoughtLayout.metadata)
                    .foregroundColor(.holoTextSecondary)

                Spacer()

                if organizationState != nil {
                    Button("清除") {
                        organizationState = nil
                    }
                    .font(ThoughtLayout.metadata)
                    .foregroundColor(.holoPrimary)
                }
            }

            HStack(spacing: 8) {
                ForEach(OrganizationStateFilter.allCases, id: \.self) { state in
                    let isSelected = organizationState == state
                    Button {
                        organizationState = isSelected ? nil : state
                    } label: {
                        Text(state.rawValue)
                            .font(ThoughtLayout.secondary)
                            .foregroundColor(isSelected ? .white : .holoTextPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(isSelected ? Color.holoPrimary : Color.holoCardBackground)
                            )
                            .overlay(
                                Capsule().stroke(Color.holoBorder, lineWidth: 1)
                            )
                    }
                }
            }
        }
        .padding(16)
        .background(Color.holoCardBackground)
        .cornerRadius(HoloRadius.lg)
    }

    // MARK: - 底部按钮

    private var bottomButtons: some View {
        HStack(spacing: 12) {
            // 重置按钮
            Button {
                startDate = nil
                endDate = nil
                organizationState = nil
            } label: {
                Text("重置")
                    .font(ThoughtLayout.metadata)
                    .foregroundColor(.holoTextPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.holoBackground)
                    .cornerRadius(HoloRadius.md)
            }

            // 应用筛选按钮
            Button {
                let filters = ThoughtFilters(
                    mood: nil,
                    startDate: startDate,
                    endDate: endDate,
                    organizationState: organizationState
                )
                onApplyFilters(filters)
                dismiss()
            } label: {
                Text("应用")
                    .font(ThoughtLayout.metadata)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.holoPrimary)
                    .cornerRadius(HoloRadius.md)
            }
        }
        .padding(.horizontal, ThoughtLayout.pageInset)
        .padding(.vertical, HoloSpacing.md)
    }
}

// MARK: - FilterSection 枚举

enum FilterSection: CaseIterable {
    case dateRange
}

// MARK: - Preview

#Preview {
    ThoughtFilterSheetView(onApplyFilters: { _ in })
}
