//
//  HoloMatterDataSource.swift
//  Holo
//
//  生产数据源：在 MainActor 内读取 HoloMatterRepository（viewContext）并投影为 Sendable 值类型。
//

import Foundation

struct HoloDefaultMatterDataSource: HoloMatterDataSource {

    func activeSnapshot(limit: Int = 30) async -> HoloMatterToolSnapshot {
        let records = await MainActor.run { () -> [HoloMatterToolRecord] in
            let repo = HoloMatterRepository.shared
            let active = Array(repo.matters(lifecycles: [.active]).prefix(max(1, limit)))
            guard !active.isEmpty else { return [] }
            let loopsByMatter = repo.openLoops(matterIDs: active.map(\.id), activeOnly: true)
            return active.map { matter in
                let loops = loopsByMatter[matter.id] ?? []
                let openCount = loops.filter { $0.stateRaw == HoloMatterOpenLoopState.open.rawValue }.count
                let waitingCount = loops.filter { $0.stateRaw == HoloMatterOpenLoopState.waiting.rawValue }.count
                let titles = loops
                    .map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                return HoloMatterToolRecord(
                    id: matter.id,
                    title: matter.title,
                    typeLabel: matter.typeLabel,
                    phase: matter.phaseRaw,
                    targetDate: matter.targetDate,
                    updatedAt: matter.updatedAt,
                    openLoopCount: openCount,
                    waitingLoopCount: waitingCount,
                    openLoopTitles: Array(titles.prefix(5))
                )
            }
        }
        return HoloMatterToolSnapshot(activeMatters: records)
    }
}
