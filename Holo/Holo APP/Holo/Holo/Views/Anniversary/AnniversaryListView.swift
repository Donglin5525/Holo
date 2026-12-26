//
//  AnniversaryListView.swift
//  Holo
//
//  纪念日列表页 —— 系统 List + swipeActions + 空状态
//

import CoreData
import SwiftUI

/// 列表页 sheet 目标（新增 / 编辑某个纪念日）
enum AnniversarySheetTarget: Identifiable {
    case add
    case edit(Anniversary)
    var id: String {
        switch self {
        case .add: return "add"
        case .edit(let item): return "edit-\(item.id)"
        }
    }
}

struct AnniversaryListView: View {

    let onBack: () -> Void
    /// 深链点名要打开的纪念日（通知/小组件/搜索/AI 回执）：列表就绪后定位并打开详情。
    /// 打开或确认不存在后经 onPendingDetailConsumed 清空，避免下次进页签重复弹出
    var pendingDetailID: UUID?
    var onPendingDetailConsumed: (() -> Void)?

    @Environment(\.holoContentWidth) private var anniversaryContentWidth
    @State private var anniversaries: [Anniversary] = []
    @State private var isInitialContentReady = false
    @State private var detailAnniversary: Anniversary?
    @State private var selectedSplitAnniversary: Anniversary?
    @State private var anniversaryToDelete: Anniversary?

    private var isSplitLayout: Bool {
        HoloLayoutPolicy.isSplitReady(contentWidth: anniversaryContentWidth)
    }

    /// 统一的 sheet 状态：新增 / 编辑
    @State private var sheetTarget: AnniversarySheetTarget?

    private var repository: AnniversaryRepository { AnniversaryRepository.shared }

    // MARK: - Body

    var body: some View {
        ZStack {
            Color.holoToolBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                headerView

                if anniversaries.isEmpty {
                    if isInitialContentReady {
                        emptyState
                    } else {
                        Spacer()
                    }
                } else if isSplitLayout {
                    let masterWidth = HoloLayoutPolicy.masterColumnWidth(forSplitWidth: anniversaryContentWidth ?? 834)
                    HStack(spacing: 0) {
                        anniversaryList
                            .frame(width: masterWidth)

                        Rectangle()
                            .fill(Color.holoToolBorder)
                            .frame(width: 0.5)
                            .ignoresSafeArea()

                        if let current = selectedSplitAnniversary ?? heroItem ?? anniversaries.first {
                            AnniversaryDetailView(anniversary: current) {
                                selectedSplitAnniversary = nil
                            }
                            .id(current.id)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            Spacer()
                        }
                    }
                } else {
                    anniversaryList
                }
            }
        }
        #if canImport(UIKit)
        .navigationBarHidden(true)
        #endif
        .task {
            await CoreDataStack.shared.waitUntilReady()
            #if DEBUG && targetEnvironment(simulator)
            AnniversaryRingUITestSeeder.seedIfNeeded(context: repository.context)
            #endif
            repository.setup()
            _ = await AnniversaryTaskGenerator.shared.generateDueTasks()
            refreshList()
            withAnimation(HoloAnimation.enter) {
                isInitialContentReady = true
            }
            openPendingDetail()
        }
        // 已停在纪念日页签时再次收到点名深链：页签视图不重建，靠这里接住
        .onChange(of: pendingDetailID) { _, _ in
            openPendingDetail()
        }
        .onReceive(NotificationCenter.default.publisher(for: .anniversaryDataDidChange)) { _ in
            refreshList()
        }
        // TasksView 底部 Tab「+」转发的新增请求
        .onReceive(NotificationCenter.default.publisher(for: .anniversaryRequestAdd)) { _ in
            sheetTarget = .add
        }
        .sheet(item: $sheetTarget) { target in
            switch target {
            case .add:
                AddAnniversarySheet()
                    .macAnniversarySheetFrame()
            case .edit(let item):
                AddAnniversarySheet(editingAnniversary: item)
                    .macAnniversarySheetFrame()
            }
        }
        #if canImport(UIKit)
        .fullScreenCover(item: $detailAnniversary) { item in
            AnniversaryDetailView(anniversary: item) {
                detailAnniversary = nil
            }
            .holoContentColumn()
        }
        #else
                .sheet(item: $detailAnniversary) { item in
            AnniversaryDetailView(anniversary: item) {
                detailAnniversary = nil
            }
            .holoContentColumn()
        }
        #endif
        .holoBottomActionSheet(
            isPresented: Binding(
                get: { anniversaryToDelete != nil },
                set: { if !$0 { anniversaryToDelete = nil } }
            ),
            title: String(localized: "确认删除"),
            message: anniversaryToDelete.map { item in
                let linkedCount = linkedTaskCount(for: item)
                return linkedCount > 0
                    ? String(localized: "这个纪念日已生成 \(linkedCount) 条关联任务，你想如何处理？删除后可在「设置 → 最近删除」中整批恢复。")
                    : String(localized: "删除后可在「设置 → 最近删除」中恢复。")
            }
        ) {
            guard let item = anniversaryToDelete else { return [] }
            let linkedCount = linkedTaskCount(for: item)
            if linkedCount > 0 {
                return [
                    HoloBottomAction(String(localized: "删除纪念日及 \(linkedCount) 条关联任务"), role: .destructive) {
                        deleteAnniversary(item, deleteTasks: true)
                    },
                    HoloBottomAction(String(localized: "仅删除纪念日"), role: .destructive) {
                        deleteAnniversary(item, deleteTasks: false)
                    }
                ]
            } else {
                return [
                    HoloBottomAction(String(localized: "删除纪念日"), role: .destructive) {
                        deleteAnniversary(item, deleteTasks: false)
                    }
                ]
            }
        }
    }

    private func linkedTaskCount(for anniversary: Anniversary) -> Int {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(format: "sourceAnniversaryId == %@ AND deletedFlag == NO", anniversary.id as CVarArg)
        return (try? repository.context.count(for: request)) ?? 0
    }

    // MARK: - 顶部导航

    private var headerView: some View {
        // 右下 FAB 已承担新增（含纪念日语境）；头部不再放第二个创建入口
        // macOS：纪念日是侧边栏一级页面，标题在窗口工具栏，不显示返回与大标题
        #if os(macOS)
        EmptyView()
        #else
        HoloPageHeader(title: "纪念日", style: .large, kicker: HoloPageHeaderKicker.date(Date()), onBack: onBack, backReturnsToShellRoot: true)
        #endif
    }

    // MARK: - 列表（Hero 主卡 + 三组分组，保留系统 List 的滑动操作）

    /// Hero：到期当天的条目优先，否则最近的未来倒数
    private var heroItem: Anniversary? {
        let upcoming = anniversaries.filter { $0.daysFromToday() >= 0 }
        return upcoming.first(where: { $0.isToday }) ?? upcoming.first
    }

    private var restItems: [Anniversary] {
        anniversaries.filter { $0.id != heroItem?.id }
    }

    /// 即将到来（不重复的未来日）
    private var upcomingOnceItems: [Anniversary] {
        restItems.filter { $0.daysFromToday() >= 0 && !$0.repeatYearly }
    }

    /// 每年循环（重复的未来日，含「就是今天」但未被 Hero 选中的）
    private var yearlyItems: [Anniversary] {
        restItems.filter { $0.daysFromToday() >= 0 && $0.repeatYearly }
    }

    /// 时光已过（累计）
    private var elapsedItems: [Anniversary] {
        restItems.filter { $0.daysFromToday() < 0 }
    }

    private var anniversaryList: some View {
        List {
            // 情感焦点：Hero 主卡
            if let hero = heroItem {
                Section {
                    AnniversaryHeroCard(anniversary: hero) {
                        if isSplitLayout {
                            selectedSplitAnniversary = hero
                        } else {
                            detailAnniversary = hero
                        }
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: HoloSpacing.page, bottom: 4, trailing: HoloSpacing.page))
                    .contextMenu { rowContextMenu(hero) }
                }
            }

            if !upcomingOnceItems.isEmpty {
                section(title: String(localized: "即将到来")) {
                    ForEach(Array(upcomingOnceItems.renderable.enumerated()), id: \.element) { index, item in
                        row(item).holoStaggeredAppear(index: index)
                    }
                }
            }

            if !yearlyItems.isEmpty {
                section(title: String(localized: "每年")) {
                    ForEach(Array(yearlyItems.renderable.enumerated()), id: \.element) { index, item in
                        row(item).holoStaggeredAppear(index: upcomingOnceItems.count + index)
                    }
                }
            }

            if !elapsedItems.isEmpty {
                section(title: String(localized: "已过")) {
                    ForEach(Array(elapsedItems.renderable.enumerated()), id: \.element) { index, item in
                        row(item).holoStaggeredAppear(index: upcomingOnceItems.count + yearlyItems.count + index)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        .padding(.bottom, 100) // 给底部 Tab 栏留空间
    }

    /// 分组 Section（小标签 + 发丝线，与详情页同源）
    private func section<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        Section {
            content()
        } header: {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .tracking(2.2)
                .foregroundColor(Color.holoToolTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, 22)
                .padding(.bottom, 2)
                .textCase(nil)
                .listRowInsets(EdgeInsets())
        }
    }

    /// 普通行卡片（右滑编辑/删除 · 左滑置顶 · 长按菜单）
    private func row(_ item: Anniversary) -> some View {
        AnniversaryCardView(anniversary: item) {
            if isSplitLayout {
                selectedSplitAnniversary = item
            } else {
                detailAnniversary = item
            }
        }
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: HoloSpacing.page, bottom: 0, trailing: HoloSpacing.page))
        // 右滑：编辑 + 删除
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                sheetTarget = .edit(item)
            } label: {
                Label(String(localized: "编辑"), systemImage: "pencil")
            }
            .tint(.holoPrimary)

            Button(role: .destructive) {
                anniversaryToDelete = item
            } label: {
                Label(String(localized: "删除"), systemImage: "trash")
            }
        }
        // 左滑：置顶
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                togglePin(item)
            } label: {
                Label(item.isPinned ? String(localized: "取消置顶") : String(localized: "置顶"),
                      systemImage: item.isPinned ? "pin.slash" : "pin")
            }
            .tint(.holoInfo)
        }
        .contextMenu { rowContextMenu(item) }
    }

    @ViewBuilder
    private func rowContextMenu(_ item: Anniversary) -> some View {
        Button {
            sheetTarget = .edit(item)
        } label: {
            Label(String(localized: "编辑"), systemImage: "pencil")
        }
        Button {
            togglePin(item)
        } label: {
            Label(item.isPinned ? String(localized: "取消置顶") : String(localized: "置顶"),
                  systemImage: item.isPinned ? "pin.slash" : "pin")
        }
        Button(role: .destructive) {
            anniversaryToDelete = item
        } label: {
            Label(String(localized: "删除"), systemImage: "trash")
        }
    }

    // MARK: - 空状态

    private var emptyState: some View {
        #if os(macOS)
        // Mac 宽窗口：编辑式左对齐空状态会把内容甩在左下、上方大片空白——改为整页居中并给出明确入口
        VStack(spacing: HoloSpacing.md) {
            Text("记下一个日子，\n以后每年回来写一句话。")
                .font(.holoEditorialSerif(size: 22))
                .lineSpacing(6)
                .multilineTextAlignment(.center)
                .foregroundColor(.holoToolText)
            Text("生日、在一起的那天、倒数日都可以。\n每过一年，多一圈年轮。")
                .font(.system(size: 13))
                .lineSpacing(5)
                .multilineTextAlignment(.center)
                .foregroundColor(.holoToolTextSecondary)
            Button {
                sheetTarget = .add
            } label: {
                Text("添加纪念日")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.holoToolText).frame(height: 1) }
            }
            .buttonStyle(.plain)
            .padding(.top, HoloSpacing.xs)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        VStack(alignment: .leading, spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                Text("记下一个日子，\n以后每年回来写一句话。")
                    .font(.holoEditorialSerif(size: 22))
                    .lineSpacing(6)
                    .foregroundColor(.holoToolText)
                    .fixedSize(horizontal: false, vertical: true)
                Text("生日、在一起的那天、倒数日都可以。\n每过一年，多一圈年轮。")
                    .font(.system(size: 13))
                    .lineSpacing(5)
                    .foregroundColor(.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) {
                Rectangle().fill(Color.holoToolText).frame(height: 1)
            }
            .padding(.horizontal, HoloSpacing.page + 12)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
        #endif
    }

    // MARK: - 操作

    private func refreshList() {
        anniversaries = repository.sortedForDisplay
    }

    /// 深链点名的那一条：列表里的按当前布局打开（宽屏右栏 / 窄屏全屏）；
    /// 已归档的仍可打开；已删除的提示后留在列表，不开空页
    private func openPendingDetail() {
        guard let id = pendingDetailID else { return }
        onPendingDetailConsumed?()
        guard let item = anniversaries.first(where: { $0.id == id }) ?? repository.anniversary(by: id) else {
            HoloToastCenter.shared.show(String(localized: "该纪念日已被删除"), type: .info)
            return
        }
        if isSplitLayout {
            selectedSplitAnniversary = item
        } else {
            detailAnniversary = item
        }
    }

    private func togglePin(_ item: Anniversary) {
        Task { try? await repository.togglePin(item) }
    }

    /// 纪念日与「连带删除的关联任务」同一次保存进回收站：恢复时一并回来
    private func deleteAnniversary(_ item: Anniversary, deleteTasks: Bool) {
        HapticManager.warning()
        Task {
            try? await repository.softDeleteAnniversary(item, deletingLinkedTasks: deleteTasks)
        }
    }
}


private extension View {
    /// Mac 弹窗限高：默认窗口下不得高于窗口，否则底部/取消钮被切（N-02）
    @ViewBuilder
    func macAnniversarySheetFrame() -> some View {
        #if os(macOS)
        self.frame(minWidth: 440, idealWidth: 480, minHeight: 420, idealHeight: 560, maxHeight: 640)
        #else
        self
        #endif
    }
}
