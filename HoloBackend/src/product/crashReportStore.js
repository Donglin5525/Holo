/**
 * 崩溃与卡顿诊断报告存储（SQLite）
 * - iOS 端 HoloHangDiagnosticCollector 经 MetricKit 取得诊断后落盘，由
 *   HoloProductAnalytics 在下次启动批量补报到这里。
 * - 主键 id = 客户端确定性生成的报告 id：上报失败重试 INSERT OR IGNORE 幂等去重。
 * - 隐私契约：仅技术元数据（异常类型/信号/调用栈/系统与机型标识），不含任何用户内容。
 * - 180 天滚动保留，与 product_events 一致，写入时顺手清理过期行。
 */

export const RETENTION_MS = 180 * 24 * 60 * 60 * 1000;

export function createCrashReportStore(db) {
  const insertStmt = db.prepare(`
    INSERT OR IGNORE INTO crash_reports (
      id, device_id, kind, timestamp_ms, app_version, build_channel,
      device_model, os_version, summary, payload, received_at_ms
    ) VALUES (
      @id, @device_id, @kind, @timestamp_ms, @app_version, @build_channel,
      @device_model, @os_version, @summary, @payload, @received_at_ms
    )
  `);
  const purgeStmt = db.prepare(`
    DELETE FROM crash_reports WHERE received_at_ms <= ?
  `);
  const countStmt = db.prepare(`
    SELECT COUNT(*) AS total FROM crash_reports
  `);
  const listRecentStmt = db.prepare(`
    SELECT * FROM crash_reports
    ORDER BY timestamp_ms DESC
    LIMIT ?
  `);

  return {
    /** 批量写入；返回实际新增条数（重复 id 不计） */
    insertBatch(deviceId, reports, now = Date.now()) {
      const rows = reports.map((report) => ({
        id: report.id,
        device_id: deviceId,
        kind: report.kind,
        timestamp_ms: report.timestampMs,
        app_version: report.appVersion ?? null,
        build_channel: report.buildChannel ?? null,
        device_model: report.deviceModel ?? null,
        os_version: report.osVersion ?? null,
        summary: report.summary ?? null,
        payload: report.payload ?? null,
        received_at_ms: now,
      }));
      const write = db.transaction(() => {
        let inserted = 0;
        for (const row of rows) {
          inserted += insertStmt.run(row).changes;
        }
        return inserted;
      });
      const inserted = write();
      purgeStmt.run(now - RETENTION_MS);
      return inserted;
    },

    count() {
      return countStmt.get().total;
    },

    listRecent(limit = 100) {
      return listRecentStmt.all(limit);
    },
  };
}
