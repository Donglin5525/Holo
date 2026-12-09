//
//  TodayJudgmentUITestSeeder.swift
//  Holo
//
//  「今日判断」UI 走查数据播种（2026-12-06 今天页重做）
//  仅 DEBUG + UITEST_SEED_TODAY_JUDGMENT：幂等创建一条今天到期的任务，并写入当天缓存的判断
//  （一条指向该任务的活短句 + 一条指向不存在任务的过期短句），无需 AI 授权即可走查渲染与纠错。
//

#if DEBUG
import Foundation

@MainActor
enum TodayJudgmentUITestSeeder {

    static let taskTitle = "UITEST-提交周报"

    /// 14 天支出播种（幂等：按备注前缀判重），用于走查「钱」区块柱图。
    static func seedSpendingIfNeeded() async {
        guard ProcessInfo.processInfo.arguments.contains("UITEST_SEED_TODAY_JUDGMENT") else { return }
        let repo = FinanceRepository.shared
        guard let account = try? await repo.getDefaultAccount(),
              let categories = try? await repo.getCategories(by: .expense), !categories.isEmpty else {
            NSLog("[TodayJudgmentSeeder] 缺默认账户或支出分类，跳过支出播种")
            return
        }
        let marker = "UITEST-支出"
        let existing = (try? await repo.getStatisticsTransactions(
            from: Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date(), to: Date().addingTimeInterval(86_400))) ?? []
        guard !existing.contains(where: { $0.note == marker }) else { return }
        let amounts: [Decimal] = [58, 90, 35, 120, 66, 48, 150, 72, 40, 95, 60, 55, 80, 30]
        // 只有叶子分类才允许记账：逐个试，第一笔成功的分类沿用到其余
        var usable: Category?
        for (i, amount) in amounts.enumerated() {
            let date = Calendar.current.date(byAdding: .day, value: i - 13, to: Date()) ?? Date()
            if let category = usable {
                _ = try? await repo.addTransaction(amount: amount, type: .expense, category: category, account: account, date: date, note: marker)
            } else {
                for category in categories {
                    if (try? await repo.addTransaction(amount: amount, type: .expense, category: category, account: account, date: date, note: marker)) != nil {
                        usable = category
                        break
                    }
                }
                if usable == nil { NSLog("[TodayJudgmentSeeder] 没有可记账的叶子分类"); return }
            }
        }
    }

    static func seedIfNeeded() {
        guard ProcessInfo.processInfo.arguments.contains("UITEST_SEED_TODAY_JUDGMENT") else { return }
        DarkModeManager.shared.currentSetting = ProcessInfo.processInfo.arguments.contains("UITEST_GOAL_DARK") ? .dark : .light
        let repo = TodoRepository.shared
        let task: TodoTask
        if let existing = repo.searchTasks(keyword: taskTitle).first(where: { $0.title == taskTitle }) {
            task = existing
        } else if let created = try? repo.createTask(
            title: taskTitle, dueDate: Calendar.current.startOfDay(for: Date()), isAllDay: true) {
            task = created
        } else {
            return
        }

        let dir = UnderstandingShadowRunner.storageDirectory()
        let dayKey = HoloShortTermEventLedger.dayKey(for: Date())
        let taskID = task.id.uuidString
        let opening = "周报今天截止，其余随意；之前提到的那件事已经办完了。"
        let payload = HoloTodayBriefPayload(
            schemaVersion: 2,
            openingLine: opening,
            items: [HoloTodayBriefActionItem(
                id: "task:\(taskID)", title: "提交周报", reason: "今天截止", kind: .task, taskID: taskID)],
            avoidNote: "晚上 9 点后别再处理评审意见",
            claims: [
                HoloTodayBriefClaim(
                    text: "周报今天截止", fact: "task:\(taskID)",
                    evidence: .init(detail: "「\(taskTitle)」是今天的待办", source: "任务"), entityName: taskTitle),
                HoloTodayBriefClaim(
                    text: "之前提到的那件事已经办完了", fact: "task:\(UUID().uuidString)",
                    evidence: .init(detail: "不会显示", source: "任务"), entityName: "已不存在的任务")
            ])
        var cache = HoloTodayBriefCacheStore.load(directory: dir, currentDayKey: dayKey)
        let key = HoloTodayBriefCacheStore.cacheKey(dayKey: dayKey, userNote: nil)
        cache.recordsByKey[key] = HoloTodayBriefRecord(
            dayKey: dayKey, userNote: nil, source: .aiFlash, generatedAt: Date(), payload: payload, referencedEventIDs: [])
        cache.activeKeyByDay[dayKey] = key
        try? cache.save(to: dir)
    }
}
#endif
