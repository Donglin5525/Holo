//
//  FinanceComponents.swift
//  Holo
//
//  财务模块共用组件
//

import SwiftUI
import CoreData

nonisolated struct HoloRectCorner: OptionSet {
    let rawValue: Int

    static let topLeft = HoloRectCorner(rawValue: 1 << 0)
    static let topRight = HoloRectCorner(rawValue: 1 << 1)
    static let bottomLeft = HoloRectCorner(rawValue: 1 << 2)
    static let bottomRight = HoloRectCorner(rawValue: 1 << 3)
    static let allCorners: HoloRectCorner = [.topLeft, .topRight, .bottomLeft, .bottomRight]
}

/// 支持只圆化指定角的 Shape
struct RoundedCorner: Shape {
    var radius: CGFloat = 0
    var corners: HoloRectCorner = .allCorners

    func path(in rect: CGRect) -> Path {
        var path = Path()

        // 如果所有角都圆角化，直接用圆角矩形
        if corners == .allCorners {
            return Path(roundedRect: rect, cornerRadius: radius)
        }

        // 否则手动绘制路径
        let w = rect.width
        let h = rect.height
        let r = min(radius, min(w, h) / 2)

        // 起点：左上角
        path.move(to: CGPoint(x: rect.minX + (corners.contains(.topLeft) ? r : 0), y: rect.minY))

        // 顶边 + 右上角
        path.addLine(to: CGPoint(x: rect.maxX - (corners.contains(.topRight) ? r : 0), y: rect.minY))
        if corners.contains(.topRight) {
            path.addArc(
                center: CGPoint(x: rect.maxX - r, y: rect.minY + r),
                radius: r,
                startAngle: .degrees(-90),
                endAngle: .degrees(0),
                clockwise: false
            )
        } else {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }

        // 右边 + 右下角
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - (corners.contains(.bottomRight) ? r : 0)))
        if corners.contains(.bottomRight) {
            path.addArc(
                center: CGPoint(x: rect.maxX - r, y: rect.maxY - r),
                radius: r,
                startAngle: .degrees(0),
                endAngle: .degrees(90),
                clockwise: false
            )
        } else {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        }

        // 底边 + 左下角
        path.addLine(to: CGPoint(x: rect.minX + (corners.contains(.bottomLeft) ? r : 0), y: rect.maxY))
        if corners.contains(.bottomLeft) {
            path.addArc(
                center: CGPoint(x: rect.minX + r, y: rect.maxY - r),
                radius: r,
                startAngle: .degrees(90),
                endAngle: .degrees(180),
                clockwise: false
            )
        } else {
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }

        // 左边 + 左上角
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + (corners.contains(.topLeft) ? r : 0)))
        if corners.contains(.topLeft) {
            path.addArc(
                center: CGPoint(x: rect.minX + r, y: rect.minY + r),
                radius: r,
                startAngle: .degrees(180),
                endAngle: .degrees(270),
                clockwise: false
            )
        } else {
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        }

        path.closeSubpath()
        return path
    }
}

// MARK: - Finance Ledger View（集成周视图 + 月历 + 弹窗月历 + 按日筛选）

/// 账本列表视图（集成日历组件）
/// 修复：① 日历 icon 弹出底部抽屉  ② 展开月历时隐藏周视图
///       ③ 安全区避开灵动岛  ④ 单日期标题  ⑤ 返回按钮 + 手势

// MARK: - Summary Card

/// 收支概览卡片
/// 设计原则：去边框化、微观渐变、负空间平衡、毛玻璃
struct SummaryCard: View {
    let title: String
    let amount: Decimal
    let iconName: String
    let iconColor: Color
    let gradientStart: Color
    let gradientEnd: Color
    let strokeColor: Color
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 图标 + 标题，留白充足
            HStack(spacing: HoloSpacing.sm) {
                ZStack {
                    Circle()
                        .fill(iconColor.opacity(0.08))
                        .frame(width: 36, height: 36)
                    Image(systemName: iconName)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(iconColor)
                }
                Text(title)
                    .holoText(.supporting)
                    .foregroundColor(.holoToolTextSecondary)
            }
            
            Spacer(minLength: 16)
            
            // 金额，留白呼吸（数字滚动：切月份/记账后金额平滑滚动到新值）
            Text(NumberFormatter.compactCurrency(amount))
                .holoText(.sectionTitle)
                .foregroundColor(.holoToolText)
                .contentTransition(.numericText())
                .animation(HoloAnimation.smooth, value: amount)
                .minimumScaleFactor(0.7)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 136)
        .padding(HoloSpacing.lg) // 负空间：更大内边距
.holoSurface()
    }
}

// MARK: - Date Divider

/// 日期分隔线
struct DateDivider: View {
    let title: String
    
    var body: some View {
        HStack {
            VStack {
                Divider()
                    .background(Color.holoDivider)
            }
            
            Text(title)
                .font(.holoLabel)
                .foregroundColor(.holoToolTextSecondary)
                .padding(.horizontal, HoloSpacing.md)
                .background(Color.holoToolBackground)
            
            VStack {
                Divider()
                    .background(Color.holoDivider)
            }
        }
        .padding(.vertical, HoloSpacing.md)
    }
}

// MARK: - Transaction Row View

/// 交易行视图
struct TransactionRowView: View {
    let transaction: Transaction
    var isCompact: Bool = false
    var showsDate: Bool = false
    /// iPad 双栏选中态（右栏详情联动左栏高亮）
    var isSelected: Bool = false
    /// 账本首页流水行（2026-11-30 财务首页 v2）：分类图标 + 15pt 标题 + 11pt 副标题 +
    /// 15pt 等宽金额；收入绿色加「+」号，支出墨色。其他页面不传，保持原样
    var ledgerStyle: Bool = false
    /// 父列表已批量预取退款总额时直接传入（nil = 行内自行按需查询；.some(amount) = 已预取，跳过逐行 .task 查库）
    var preloadedRefundTotal: Decimal?? = nil
    /// 定位高亮（2026-12-02）：搜索「跳当日」/长按退款「查看原消费」的落点行。
    /// 左侧朱砂竖标 + 暖色浅底，与双栏选中态（主色浅底）互斥——选中是用户主动点，定位是系统引导
    var isLocateHighlighted: Bool = false
    let onTap: () -> Void

    /// 原交易的累计退款（「已退 ¥X」徽章；nil=无退款）。退款笔自身徽章走 isRefund 本地判断
    @State private var refundedTotal: Decimal?
    @ObservedObject private var categoryNames = FinanceCategoryNameCache.shared

    private var categoryPresentation: FinanceCategoryRowPresentation {
        let category = transaction.category.flatMap { $0.isInvalidated ? nil : $0 }
        return FinanceCategoryRowPresentation(
            note: transaction.note,
            categoryName: category?.name,
            parentName: category.flatMap { categoryNames.parentName(for: $0) }
        )
    }

    /// 搜索结果始终保留账户，普通列表只显示非默认账户。
    private var accountName: String? {
        guard let account = transaction.account, !account.isInvalidated,
              showsDate || !account.isDefault else { return nil }
        return account.name
    }

    /// 标题下方的退款族徽章：退款笔「退款」/ 原交易「已退 ¥X」。
    /// 独立成行不与标题挤同一行（徽章带金额太长会把科目名挤成省略号）
    private var refundBadgeText: String? {
        if transaction.isRefund { return String(localized: "退款") }
        let resolvedTotal = preloadedRefundTotal ?? refundedTotal
        if let resolvedTotal, resolvedTotal > 0 {
            return String(localized: "已退 ¥\(resolvedTotal.formattedAsCurrency())")
        }
        return nil
    }

    /// 支出原交易的退款累计查询（列表行懒加载内跑，索引查询；父列表已批量预取时直接跳过）
    private func refreshRefundBadge() async {
        guard preloadedRefundTotal == nil else { return }
        // 刚删除的交易：行还在退场动画或他处屏幕上时收到删除完成广播，不得访问已死对象，
        // 也不得写 refundedTotal（@State 写入会重算 body，body 读已死属性同样闪退）
        guard !transaction.isInvalidated else { return }
        guard transaction.transactionType == .expense, !transaction.isRefund else {
            refundedTotal = nil
            return
        }
        let refunds = (try? await FinanceRepository.shared.getRefunds(for: transaction)) ?? []
        let total = refunds.reduce(Decimal(0)) { $0 + $1.amountAsDecimal }
        refundedTotal = total > 0 ? total : nil
    }

    /// 是否有备注
    private var hasRemark: Bool {
        if let remark = transaction.remark, !remark.isEmpty {
            return true
        }
        return false
    }

    private var compactMetadataText: String? {
        var parts: [String] = []

        if showsDate {
            parts.append(formatDateTime(transaction.date))
        }
        if hasRemark, let remark = transaction.remark {
            parts.append(remark)
        }
        let text = parts.joined(separator: " · ")
        return text.isEmpty ? nil : text
    }

    /// 搜索的日期与备注保留在左侧；账户统一显示在右侧金额下方。
    private var searchMetadataText: String {
        var parts = [formatDateTime(transaction.date)]
        if hasRemark, let remark = transaction.remark {
            parts.append(remark)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Button(action: onTap) {
            // 列表行风格：左侧分类信息，右侧金额严格对齐
            HStack(alignment: .top, spacing: isCompact ? 10 : HoloSpacing.md) {
                // 分类图标（账本流水行同样保留，只缩小一档）
                categoryIcon

                VStack(alignment: .leading, spacing: 4) {
                    // 主标题 + 分期标签
                    HStack(spacing: 4) {
                        titleText
                            .foregroundColor(.holoToolText)
                            .lineLimit(1)
                            .layoutPriority(1)

                        // 分期期数胶囊，如 "3/12期"
                        if let label = transaction.installmentLabel {
                            CardBadge(text: label, color: .holoPrimary)
                                .fixedSize()
                        }
                    }

                    // 分类路径（父级 > 分类）：紧凑变体按需显示——标题是备注时路径行
                    // 补分类身份；无备注时标题即分类名，恒显路径行是重复信息
                    //（2026-11-16 明细页降密度拍板）。非紧凑（账本/搜索/双栏）保持恒显。
                    if !isCompact || hasRemark {
                        TransactionCategoryPathView(presentation: categoryPresentation)
                    }

                    // 退款标记排在分类之后，保持分类路径的固定位置。
                    if let refundBadgeText {
                        Text(refundBadgeText)
                            .font(.holoTinyLabel)
                            .foregroundColor(.holoSuccessDark)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Color.holoSuccessDark.opacity(0.12))
                            .clipShape(Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    if isCompact {
                        if let compactMetadataText {
                            Text(compactMetadataText)
                                .font(.holoLabel)
                                .foregroundColor(.holoToolTextSecondary)
                                .lineLimit(1)
                        }
                    } else if showsDate {
                        Text(searchMetadataText)
                            .font(.holoLabel)
                            .foregroundColor(.holoToolTextSecondary)
                            .lineLimit(1)
                    } else {
                        // 副标题：有备注显示备注，无备注不显示副标题
                        if hasRemark, let remark = transaction.remark {
                            Text(remark)
                                .font(subtitleFont)
                                .foregroundColor(.holoToolTextSecondary)
                                .lineLimit(1)
                        }

                        // 挂靠的财务项目（如东京旅行）
                        if let tag = FinanceProjectTagCache.lookup(transaction.financeProjectId) {
                            Text("\(tag.icon) \(tag.name)")
                                .font(subtitleFont)
                                .foregroundColor(.holoToolTextSecondary.opacity(0.7))
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 0)

                // 金额：右侧对齐，空间不足时自动缩放
                VStack(alignment: .trailing, spacing: HoloSpacing.xs) {
                    amountText
                        .monospacedDigit()
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                    if let accountName {
                        Text(accountName)
                            .font(.holoLabel)
                            .foregroundColor(.holoToolTextSecondary)
                            .lineLimit(1)
                            .frame(maxWidth: HoloSpacing.xxl * 2, alignment: .trailing)
                    }
                }
                .layoutPriority(1)
            }
            .padding(.leading, isCompact ? 6 : 11)
            .padding(.trailing, isCompact ? HoloSpacing.sm : HoloSpacing.md)
            // 紧凑行上下留白放宽一档（xs→sm，2026-11-16 明细页降密度拍板），
            // 热区由 holoRowHitArea 保底 ≥44pt 不受影响
            .padding(.vertical, isCompact ? HoloSpacing.sm : 10)
            .background(
                // 双栏选中高亮：主色浅底，与右栏详情建立视觉对应
                isSelected
                    ? AnyShapeStyle(Color.holoPrimary.opacity(0.10))
                    : AnyShapeStyle(Color.clear)
            )
            .background {
                // 定位高亮：暖色浅底 + 左侧朱砂竖标（搜索跳当日 / 查看原消费落点）
                if isLocateHighlighted {
                    HStack(spacing: 0) {
                        Rectangle().fill(Color.holoToolAction).frame(width: 3)
                        Spacer(minLength: 0)
                    }
                    .background(Color.holoToolAction.opacity(0.10))
                }
            }
            .holoRowHitArea()
        }
        .buttonStyle(HoloPressStyle())
        .holoRecordArrival(transaction.id, domain: .finance)
        .task(id: transaction.id) { await refreshRefundBadge() }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in
            Task { await refreshRefundBadge() }
        }
    }
    
    /// 分类色（图标底色 / 账本色点共用）
    private var categoryColor: Color {
        let cat = transaction.category
        return (cat?.isDeleted ?? false) ? .holoPrimary : (cat?.swiftUIColor ?? .holoPrimary)
    }

    /// 分类图标
    private var categoryIcon: some View {
        let iconName = transaction.category?.icon ?? "questionmark.folder.fill"
        return CategoryIconBadge(iconName: iconName, color: categoryColor, diameter: (isCompact || ledgerStyle) ? 40 : 48)
    }

    @ViewBuilder
    private var titleText: some View {
        if ledgerStyle {
            Text(categoryPresentation.title)
                .font(.system(size: 15, weight: .medium))
        } else {
            Text(categoryPresentation.title)
                .holoText(.body)
        }
    }

    private var subtitleFont: Font {
        ledgerStyle ? .system(size: 11) : .holoLabel
    }

    /// 金额：账本流水行收入写绿色「+¥X」，与支出一眼区分
    @ViewBuilder
    private var amountText: some View {
        if ledgerStyle {
            let isIncome = transaction.transactionType == .income
            Text(verbatim: isIncome ? "+\(transaction.formattedAmount)" : transaction.formattedAmount)
                .font(.system(size: 15))
                .foregroundColor(isIncome ? .holoSuccess : .holoToolText)
        } else {
            Text(transaction.formattedAmount)
                .holoText(.body)
                .foregroundColor(transaction.transactionType == .expense ? .holoToolText : .holoSuccess)
        }
    }

    /// 行级格式化器缓存：本视图在列表/搜索结果里每行每渲染周期都会调到，
    /// 每次 new DateFormatter 约 1ms，几十可见行即几十毫秒纯构造
    /// （2026-10-30 性能审计 C9；缓存范式同 TaskQuadrantBoardView）
    private static let sameYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMdHHmm")
        return f
    }()

    private static let crossYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("yMMMdHHmm")
        return f
    }()

    private func formatDateTime(_ date: Date) -> String {
        // 同年省略年份，跨年带年份，避免跨年列表（如搜索结果）产生年份歧义
        let f = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
            ? Self.sameYearFormatter : Self.crossYearFormatter
        return f.string(from: date)
    }
}

// MARK: - Preview

#Preview {
    FinanceView()
}

// MARK: - 页面头主操作（新增）圆钮

/// 与习惯页一致的朱砂色 38pt 圆钮（44pt 热区），用于 HoloPageHeader 右侧主操作
struct FinanceHeaderAddButton: View {
    let accessibilityLabelText: String
    let accessibilityId: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.holoToolOnAction)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.holoToolAction))
        }
        .frame(width: 44, height: 44)
        .buttonStyle(HoloPressStyle())
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityIdentifier(accessibilityId)
    }
}
