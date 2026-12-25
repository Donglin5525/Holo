//
//  HoloWidgetSnapshotStore.swift
//  Holo
//
//  主 App 与 Widget Extension 共享的 JSON 快照读写。
//

import Foundation

nonisolated struct HoloWidgetSnapshotStore {
    let directoryURL: URL

    init(directoryURL: URL = HoloWidgetSnapshotStore.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    func writeQuickActions(_ snapshot: HoloWidgetQuickActionsSnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.quickActionsFileName)
    }

    func writeFinance(_ snapshot: HoloWidgetFinanceSnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.financeFileName)
    }

    func writeThoughtMemory(_ snapshot: HoloWidgetThoughtMemorySnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.thoughtMemoryFileName)
    }

    func writeHabit(_ snapshot: HoloWidgetHabitSnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.habitFileName)
    }

    func writeTodo(_ snapshot: HoloWidgetTodoSnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.todoFileName)
    }

    func writeGoal(_ snapshot: HoloWidgetGoalSnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.goalFileName)
    }

    func writeAnniversary(_ snapshot: HoloWidgetAnniversarySnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.anniversaryFileName)
    }

    func writeEntitlement(_ snapshot: HoloWidgetEntitlementSnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.entitlementFileName)
    }

    func writeThoughtWalkPool(_ snapshot: HoloWidgetThoughtWalkSnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.thoughtWalkPoolFileName)
    }

    func writeThoughtWalkSelection(_ selection: HoloWidgetThoughtWalkSelection) throws {
        try write(selection, fileName: HoloWidgetSharedContainer.thoughtWalkSelectionFileName)
    }

    func writeHealth(_ snapshot: HoloWidgetHealthSnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.healthFileName)
    }

    func writeInsightPool(_ snapshot: HoloWidgetInsightPoolSnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.insightPoolFileName)
    }

    func writeInsightSelection(_ selection: HoloWidgetInsightSelection) throws {
        try write(selection, fileName: HoloWidgetSharedContainer.insightSelectionFileName)
    }

    func writeMemory(_ snapshot: HoloWidgetMemorySnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.memoryFileName)
    }

    func writeSleep(_ snapshot: HoloWidgetSleepSnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.sleepFileName)
    }

    func writeFocus(_ snapshot: HoloWidgetFocusSnapshot) throws {
        try write(snapshot, fileName: HoloWidgetSharedContainer.focusFileName)
    }

    func writeFinanceViewModeState(_ state: HoloWidgetFinanceViewModeState) throws {
        try write(state, fileName: HoloWidgetSharedContainer.financeViewModeFileName)
    }

    func setFinanceViewModeOverride(_ mode: HoloWidgetFinanceViewMode, family: String, defaultMode: HoloWidgetFinanceViewMode) throws {
        var state = readFinanceViewModeState()
        state.setOverride(mode, family: family, defaultMode: defaultMode)
        try writeFinanceViewModeState(state)
    }

    func writeFreeHabitSlot(_ state: HoloWidgetFreeHabitSlotState) throws {
        try write(state, fileName: HoloWidgetSharedContainer.freeHabitSlotFileName)
    }

    func readQuickActions() -> HoloWidgetQuickActionsSnapshot? {
        read(HoloWidgetQuickActionsSnapshot.self, fileName: HoloWidgetSharedContainer.quickActionsFileName)
    }

    func readFinance() -> HoloWidgetFinanceSnapshot? {
        read(HoloWidgetFinanceSnapshot.self, fileName: HoloWidgetSharedContainer.financeFileName)
    }

    func readThoughtMemory() -> HoloWidgetThoughtMemorySnapshot? {
        read(HoloWidgetThoughtMemorySnapshot.self, fileName: HoloWidgetSharedContainer.thoughtMemoryFileName)
    }

    func readHabit() -> HoloWidgetHabitSnapshot? {
        read(HoloWidgetHabitSnapshot.self, fileName: HoloWidgetSharedContainer.habitFileName)
    }

    func readTodo() -> HoloWidgetTodoSnapshot? {
        read(HoloWidgetTodoSnapshot.self, fileName: HoloWidgetSharedContainer.todoFileName)
    }

    func readGoal() -> HoloWidgetGoalSnapshot? {
        read(HoloWidgetGoalSnapshot.self, fileName: HoloWidgetSharedContainer.goalFileName)
    }

    func readAnniversary() -> HoloWidgetAnniversarySnapshot? {
        read(HoloWidgetAnniversarySnapshot.self, fileName: HoloWidgetSharedContainer.anniversaryFileName)
    }

    func readEntitlement() -> HoloWidgetEntitlementSnapshot? {
        read(HoloWidgetEntitlementSnapshot.self, fileName: HoloWidgetSharedContainer.entitlementFileName)
    }

    func readThoughtWalkPool() -> HoloWidgetThoughtWalkSnapshot? {
        read(HoloWidgetThoughtWalkSnapshot.self, fileName: HoloWidgetSharedContainer.thoughtWalkPoolFileName)
    }

    func readThoughtWalkSelection() -> HoloWidgetThoughtWalkSelection? {
        read(HoloWidgetThoughtWalkSelection.self, fileName: HoloWidgetSharedContainer.thoughtWalkSelectionFileName)
    }

    func readHealth() -> HoloWidgetHealthSnapshot? {
        read(HoloWidgetHealthSnapshot.self, fileName: HoloWidgetSharedContainer.healthFileName)
    }

    func readInsightPool() -> HoloWidgetInsightPoolSnapshot? {
        read(HoloWidgetInsightPoolSnapshot.self, fileName: HoloWidgetSharedContainer.insightPoolFileName)
    }

    func readInsightSelection() -> HoloWidgetInsightSelection? {
        read(HoloWidgetInsightSelection.self, fileName: HoloWidgetSharedContainer.insightSelectionFileName)
    }

    func readMemory() -> HoloWidgetMemorySnapshot? {
        read(HoloWidgetMemorySnapshot.self, fileName: HoloWidgetSharedContainer.memoryFileName)
    }

    func readSleep() -> HoloWidgetSleepSnapshot? {
        read(HoloWidgetSleepSnapshot.self, fileName: HoloWidgetSharedContainer.sleepFileName)
    }

    func readFocus() -> HoloWidgetFocusSnapshot? {
        read(HoloWidgetFocusSnapshot.self, fileName: HoloWidgetSharedContainer.focusFileName)
    }

    func readFinanceViewModeState() -> HoloWidgetFinanceViewModeState {
        read(HoloWidgetFinanceViewModeState.self, fileName: HoloWidgetSharedContainer.financeViewModeFileName)
            ?? HoloWidgetFinanceViewModeState()
    }

    func resolvedFinanceViewMode(family: String, defaultMode: HoloWidgetFinanceViewMode) -> HoloWidgetFinanceViewMode {
        readFinanceViewModeState().resolvedMode(family: family, defaultMode: defaultMode)
    }

    func readFreeHabitSlot() -> HoloWidgetFreeHabitSlotState? {
        read(HoloWidgetFreeHabitSlotState.self, fileName: HoloWidgetSharedContainer.freeHabitSlotFileName)
    }

    private func write<T: Encodable>(_ value: T, fileName: String) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let data = try Self.encoder.encode(value)
        try data.write(to: directoryURL.appendingPathComponent(fileName), options: [.atomic])
    }

    private func read<T: Decodable>(_ type: T.Type, fileName: String) -> T? {
        let url = directoryURL.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(type, from: data)
    }

    static func defaultDirectoryURL() -> URL {
        if let appGroupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: HoloWidgetSharedContainer.appGroupIdentifier
        ) {
            return appGroupURL.appendingPathComponent(HoloWidgetSharedContainer.directoryName, isDirectory: true)
        }

        let supportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return supportURL.appendingPathComponent(HoloWidgetSharedContainer.directoryName, isDirectory: true)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

nonisolated extension HoloWidgetSnapshotStore {
    /// 桌面卡片应显示的那条想法：当天手动换过→手选那条；否则→当日主推；
    /// 候选池缺失（旧版本写入的数据）时回落单条快照。
    func resolvedThoughtWalkItem(on date: Date = Date()) -> HoloWidgetThoughtMemorySnapshot? {
        if let pool = readThoughtWalkPool(), !pool.items.isEmpty {
            if let selection = readThoughtWalkSelection(),
               selection.isActive(on: date),
               let selected = pool.items.first(where: { $0.thoughtId == selection.thoughtId }) {
                return selected
            }
            return pool.items[max(0, min(pool.featuredIndex, pool.items.count - 1))]
        }
        return readThoughtMemory()
    }

    /// 每日洞察小组件当前应展示的那一条：当天手选换过→手选条；否则→最新第一条。
    func resolvedInsightItem(on date: Date = Date()) -> HoloWidgetInsightItem? {
        guard let pool = readInsightPool(), !pool.items.isEmpty else { return nil }
        if let selection = readInsightSelection(),
           selection.isActive(on: date),
           let selected = pool.items.first(where: { $0.id == selection.insightId }) {
            return selected
        }
        return pool.items.first
    }
}
