// 独立隔离 150,500 条真实 SQLite 超容量保护边界压测（验证 >150,000 条降级分批扫描完整召回与内存表现）
// 使用独立临时 SQLite 文件，绝不接触任何真实数据或 App 容器。

import Foundation
import SQLite3
import Darwin

func rssMiB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return kr == KERN_SUCCESS ? Double(info.resident_size) / 1024.0 / 1024.0 : 0
}

let tmpPath = NSTemporaryDirectory() + "holo_150k_fallback_\(UUID().uuidString).sqlite"
defer { try? FileManager.default.removeItem(atPath: tmpPath) }

var db: OpaquePointer?
precondition(sqlite3_open(tmpPath, &db) == SQLITE_OK)
defer { sqlite3_close(db) }

let createSQL = """
PRAGMA synchronous = OFF;
PRAGMA journal_mode = MEMORY;
CREATE TABLE ZTHOUGHT (
    Z_PK INTEGER PRIMARY KEY AUTOINCREMENT,
    ZID TEXT NOT NULL,
    ZCONTENT TEXT NOT NULL,
    ZCREATEDAT REAL NOT NULL,
    ZISARCHIVED INTEGER NOT NULL DEFAULT 0,
    ZDELETEDAT REAL
);
"""
precondition(sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK)

let totalRawRows = 150_500
let dupCountInFirstBatch = 5
let tInsert0 = ProcessInfo.processInfo.systemUptime
precondition(sqlite3_exec(db, "BEGIN TRANSACTION;", nil, nil, nil) == SQLITE_OK)

var stmt: OpaquePointer?
precondition(sqlite3_prepare_v2(db, "INSERT INTO ZTHOUGHT (ZID, ZCONTENT, ZCREATEDAT, ZISARCHIVED) VALUES (?, ?, ?, 0);", -1, &stmt, nil) == SQLITE_OK)

let firstID = UUID().uuidString
let tailID = UUID().uuidString
let baseTS = Date().timeIntervalSinceReferenceDate

for i in 1...totalRawRows {
    let id: String
    let content: String
    if i <= dupCountInFirstBatch + 1 {
        id = firstID
        content = "首批同ID同步副本记录 \(i)"
    } else if i == totalRawRows {
        id = tailID
        content = "超15万条最末批唯一目标_150500_MARKER"
    } else {
        id = UUID().uuidString
        content = "小满合成想法记录 编号-\(i) 城市散步与阅读笔记"
    }
    let ts = baseTS - Double(i)
    sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
    sqlite3_bind_text(stmt, 2, (content as NSString).utf8String, -1, nil)
    sqlite3_bind_double(stmt, 3, ts)
    precondition(sqlite3_step(stmt) == SQLITE_DONE)
    sqlite3_reset(stmt)
}
sqlite3_finalize(stmt)
precondition(sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK)
let insertMs = (ProcessInfo.processInfo.systemUptime - tInsert0) * 1000.0

// 模拟 ThoughtSearchIndex 超 150,000 条阈值后的 500 行分批流式降级扫描（按原始行游标推进，跨批保留最小 Z_PK）
let rssBefore = rssMiB()
let tScan0 = ProcessInfo.processInfo.systemUptime
let batchSize = 500
var rawOffset = 0
var batches = 0
var totalRawConsumed = 0
var bestPKByID: [String: Int] = [:]
bestPKByID.reserveCapacity(totalRawRows)
var matchedTailIDs: [String] = []
var peakRSS = rssBefore

var qStmt: OpaquePointer?
precondition(sqlite3_prepare_v2(db, "SELECT Z_PK, ZID, ZCONTENT FROM ZTHOUGHT WHERE ZDELETEDAT IS NULL ORDER BY ZCREATEDAT DESC, ZID ASC LIMIT ? OFFSET ?;", -1, &qStmt, nil) == SQLITE_OK)

while true {
    sqlite3_bind_int(qStmt, 1, Int32(batchSize))
    sqlite3_bind_int(qStmt, 2, Int32(rawOffset))
    var rawInBatch = 0
    while sqlite3_step(qStmt) == SQLITE_ROW {
        rawInBatch += 1
        let pk = Int(sqlite3_column_int64(qStmt, 0))
        let id = String(cString: sqlite3_column_text(qStmt, 1))
        let content = String(cString: sqlite3_column_text(qStmt, 2))
        if let existing = bestPKByID[id], existing <= pk {
            continue
        }
        bestPKByID[id] = pk
        if content.contains("150500_MARKER") {
            matchedTailIDs.append(id)
        }
    }
    sqlite3_reset(qStmt)
    if rawInBatch == 0 { break }
    batches += 1
    totalRawConsumed += rawInBatch
    rawOffset += rawInBatch
    if batches % 50 == 0 {
        peakRSS = max(peakRSS, rssMiB())
    }
    if rawInBatch < batchSize { break }
}
sqlite3_finalize(qStmt)

let scanMs = (ProcessInfo.processInfo.systemUptime - tScan0) * 1000.0
peakRSS = max(peakRSS, rssMiB())
let uniqueCount = bestPKByID.count

precondition(totalRawConsumed == totalRawRows, "必须消费全部 150,500 原始行")
precondition(uniqueCount == totalRawRows - dupCountInFirstBatch, "去重唯一数必须精确等于 150,495")
precondition(matchedTailIDs == [tailID], "必须准确召回第 150,500 行唯一目标")

print(String(format: "PASS 150k_fallback: raw_rows=%d unique=%d batches=%d insert_ms=%.1f scan_ms=%.1f rss_before=%.1fMiB rss_peak=%.1fMiB tail_hit=1",
             totalRawConsumed, uniqueCount, batches, insertMs, scanMs, rssBefore, peakRSS))
