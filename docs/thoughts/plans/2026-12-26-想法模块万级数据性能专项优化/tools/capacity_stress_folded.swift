// 独立隔离容量压力测试（预折叠优化版）：评估 30,000 / 50,000 / 100,000 条合成想法下
// ThoughtSearchIndex 预折叠内存快照占用与检索延迟（中位数 / P95）。
// 注意：本脚本为纯 Swift 隔离内存环境，不含 SwiftUI 渲染与 Core Data SQLite 磁盘 I/O。

import Foundation
import Darwin

struct SearchRecord {
    let id: UUID
    let createdAt: Date
    let updatedAt: Date
    let isArchived: Bool
    let foldedContent: String
    let foldedTags: [String]
}

func fold(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
}

func currentRSSMiB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    let kerr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    guard kerr == KERN_SUCCESS else { return 0 }
    return Double(info.resident_size) / 1024.0 / 1024.0
}

@inline(never)
func runSearch(records: [SearchRecord], query: String) -> [UUID] {
    let fq = fold(query)
    var ids: [UUID] = []
    ids.reserveCapacity(64)
    for rec in records {
        if rec.isArchived { continue }
        if rec.foldedContent.range(of: fq, options: .literal) != nil {
            ids.append(rec.id)
            continue
        }
        var hitTag = false
        for tag in rec.foldedTags {
            if tag.range(of: fq, options: .literal) != nil {
                hitTag = true
                break
            }
        }
        if hitTag {
            ids.append(rec.id)
        }
    }
    return ids
}

func percentile(_ sorted: [Double], p: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let idx = min(sorted.count - 1, max(0, Int(ceil(p * Double(sorted.count))) - 1))
    return sorted[idx]
}

let scales = [30_000, 50_000, 100_000]
let queries: [(String, String)] = [
    ("2999", "精确编号(稀疏命中)"),
    ("街区19", "高频标签(5%命中)"),
    ("完全不存在的关键词XYZ", "无结果全扫")
]

print("scale,query_label,hits,build_ms,median_ms,p95_ms,min_ms,max_ms,rss_delta_mib")

for scale in scales {
    let rssBefore = currentRSSMiB()
    let tBuild0 = ProcessInfo.processInfo.systemUptime
    let baseDate = Date()
    var records: [SearchRecord] = []
    records.reserveCapacity(scale)
    for i in 1...scale {
        let year = (i - 1) / 3000 + 1
        let seq = (i - 1) % 3000 + 1
        let content = "小满的城市散步手记 \(year)-\(seq)。从河边走到图书馆，沿途看见正在翻新的老书店，想在周末把这段路画下来。从河边走到图书馆，沿途看见正在翻新的老书店，想在周末把这段路画下来。"
        let tag1 = "街区\((i % 20) + 1)"
        let tag2 = "散步"
        let dt = baseDate.addingTimeInterval(Double(-scale + i) * 60.0)
        records.append(SearchRecord(
            id: UUID(),
            createdAt: dt,
            updatedAt: dt,
            isArchived: false,
            foldedContent: fold(content),
            foldedTags: [fold(tag1), fold(tag2)]
        ))
    }
    let buildMs = (ProcessInfo.processInfo.systemUptime - tBuild0) * 1000.0
    let rssAfter = currentRSSMiB()
    let rssDelta = max(0, rssAfter - rssBefore)

    for (q, label) in queries {
        _ = runSearch(records: records, query: q)
        _ = runSearch(records: records, query: q)

        var samples: [Double] = []
        var hitCount = 0
        for _ in 0..<21 {
            let t0 = ProcessInfo.processInfo.systemUptime
            let hits = runSearch(records: records, query: q)
            let ms = (ProcessInfo.processInfo.systemUptime - t0) * 1000.0
            hitCount = hits.count
            samples.append(ms)
        }
        samples.sort()
        let median = samples[samples.count / 2]
        let p95 = percentile(samples, p: 0.95)
        let minV = samples.first ?? 0
        let maxV = samples.last ?? 0
        print(String(format: "%d,%@,%d,%.1f,%.2f,%.2f,%.2f,%.2f,%.1f",
                     scale, label, hitCount, buildMs, median, p95, minV, maxV, rssDelta))
    }
}
