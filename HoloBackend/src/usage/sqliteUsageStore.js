/**
 * SQLite 持久化限流存储
 * - 替代 inMemoryUsageStore
 * - INSERT ... ON CONFLICT 保证原子性
 * - 成本接口 fail-closed
 *
 * 2026-12-19 B2：consume 的返回值补上窗口结束时间 resetAt（ISO 8601，UTC），
 * 让 429 能告诉客户端「什么时候恢复」。分钟桶 = UTC 自然分钟，日桶 = UTC 自然日，
 * 与桶键严格对应；窗口算法在此导出，供想法准入守卫复用。只新增返回字段，旧调用方不受影响。
 *
 * 日志（A1，2026-12-19）：两处失败出口只输出受控描述（异常名 + 错误码 + 代码位置），
 * 不再输出原始 message——与其他出口同一口径。
 */
import { describeError } from "../errors.js";

/** 当前自然分钟结束时刻（UTC ISO）。 */
export function rateLimitMinuteReset(epochMs) {
  return new Date(Math.floor(epochMs / 60_000) * 60_000 + 60_000).toISOString();
}

/** 当前 UTC 自然日结束时刻（UTC ISO）。 */
export function rateLimitDayReset(epochMs) {
  const date = new Date(epochMs);
  return new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate() + 1)).toISOString();
}

export function createSqliteUsageStore(db, { failClosed = true } = {}) {
  const upsertStmt = db.prepare(`
    INSERT INTO rate_limits (key, count, expires_at)
    VALUES (?, 1, ?)
    ON CONFLICT(key) DO UPDATE SET count = count + 1
  `);

  const getCountStmt = db.prepare(`
    SELECT count FROM rate_limits WHERE key = ?
  `);

  const cleanupStmt = db.prepare(`
    DELETE FROM rate_limits WHERE expires_at IS NOT NULL AND expires_at < datetime('now')
  `);

  /** 定期清理过期记录 */
  function cleanup() {
    try {
      cleanupStmt.run();
    } catch (err) {
      console.error('[SqliteUsageStore] 清理失败:', describeError(err));
    }
  }

  // 每次启动清理一次
  cleanup();

  return {
    /**
     * 计一次请求并判断是否放行。
     * 返回 { allowed: true, resetAt } 或 { allowed: false, reason, resetAt }。
     * resetAt 是被拒时应当等到的时间；放行时是当前分钟窗口的结束时间。
     */
    consume({ deviceId, purpose, minuteLimit, dailyLimit }) {
      try {
        const now = new Date();
        const minuteKey = `${deviceId}:${purpose}:${toISOStringMinute(now)}`;
        const dayKey = `${deviceId}:${purpose}:${toISOStringDay(now)}`;

        const minuteExpires = new Date(now.getTime() + 60_000).toISOString();
        const dayExpires = new Date(now.getTime() + 86_400_000).toISOString();

        // 检查分钟限制
        const minuteRow = getCountStmt.get(minuteKey);
        if (minuteRow && minuteRow.count >= minuteLimit) {
          return { allowed: false, reason: 'minute_limit', resetAt: rateLimitMinuteReset(now.getTime()) };
        }

        // 检查日限制
        const dayRow = getCountStmt.get(dayKey);
        if (dailyLimit > 0 && dayRow && dayRow.count >= dailyLimit) {
          return { allowed: false, reason: 'daily_limit', resetAt: rateLimitDayReset(now.getTime()) };
        }

        // 原子计数 +1
        const transaction = db.transaction(() => {
          upsertStmt.run(minuteKey, minuteExpires);
          upsertStmt.run(dayKey, dayExpires);
        });
        transaction();

        // 偶尔清理
        if (Math.random() < 0.01) cleanup();

        return { allowed: true, resetAt: rateLimitMinuteReset(now.getTime()) };

      } catch (err) {
        console.error('[SqliteUsageStore] consume 失败:', describeError(err));

        // 成本接口 fail-closed：写入失败时拒绝请求
        if (failClosed) {
          return { allowed: false, reason: 'storage_error' };
        }

        // 非成本接口 fail-open
        return { allowed: true };
      }
    },

    cleanup,
  };
}

function toISOStringMinute(date) {
  return date.toISOString().slice(0, 16);
}

function toISOStringDay(date) {
  return date.toISOString().slice(0, 10);
}
