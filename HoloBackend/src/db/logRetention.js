/**
 * 日志保留期清理（2026-12-19 后端优化执行包 A1.2.6）。
 *
 * - 启动时清一次，之后按固定周期低峰清理；不在请求路径上做全表删除。
 * - 分批删除（每批一个短事务，批间让出事件循环），带单轮上限，避免长事务阻塞主链路。
 * - 失败只计数并保留受控原因，不抛出、不影响业务；句柄可停止，供关停汇总调用。
 * - 时钟与定时器可注入，测试用临时库验证保留期边界。
 *
 * 表结构约定：`created_at TEXT`，值为 SQLite 的 `datetime('now')`（UTC，`YYYY-MM-DD HH:MM:SS`）。
 * 判定为过期的条件是严格早于截止时刻，正好落在临界值的行保留。
 */
import { describeError } from "../errors.js";

const DAY_MS = 24 * 3600 * 1000;
const NAME_PATTERN = /^[a-z_][a-z0-9_]*$/;

/** UTC 毫秒 → SQLite datetime 文本（秒精度）。 */
export function toSqliteUtc(ms) {
  return new Date(Math.floor(ms / 1000) * 1000).toISOString().slice(0, 19).replace("T", " ");
}

/**
 * 分批删除单张表里早于保留期的行，返回删除数。
 * 供清理器与各日志存储的启动清理共用，保证删除口径一致。
 */
export async function deleteExpiredRows(
  db,
  { table, column = "created_at", retentionDays, unit = null, now = Date.now, batchLimit = 1000, maxBatches = 200, beforeDelete = null },
  { yieldBetween = () => new Promise((resolve) => setImmediate(resolve)) } = {},
) {
  assertIdentifier("table", table);
  assertIdentifier("column", column);
  // 列里实际存的是毫秒整数、却没声明 unit 时直接拒绝：SQLite 里整数永远小于文本，
  // 按文本日期比较会把整张表判成过期并全部删除。
  if (unit !== "ms" && !column.endsWith("_ms")) {
    const sample = db.prepare(`SELECT typeof(${column}) AS t FROM ${table} WHERE ${column} IS NOT NULL LIMIT 1`).get();
    if (sample?.t === "integer") {
      throw new Error(`Refusing to sweep ${table}.${column}: integer timestamps require unit: "ms"`);
    }
  }
  const cutoffMs = now() - retentionDays * DAY_MS;
  // 毫秒时间列：列名以 _ms 结尾，或显式声明 unit: "ms"（如后台成本表的 created_at）
  const cutoff = unit === "ms" || column.endsWith("_ms") ? cutoffMs : toSqliteUtc(cutoffMs);
  // 删除前钩子：需要先把过期行聚合成汇总的表（如业务事件）在这里完成
  if (beforeDelete) await beforeDelete(cutoffMs);
  // 先探测：没有过期行时不进入删除循环，也不占用写事务。
  const expired = db.prepare(`SELECT COUNT(*) AS count FROM ${table} WHERE ${column} < ?`).get(cutoff).count;
  if (expired === 0) return 0;

  const deleteBatch = db.prepare(
    `DELETE FROM ${table} WHERE rowid IN (SELECT rowid FROM ${table} WHERE ${column} < ? LIMIT ?)`,
  );
  let deleted = 0;
  for (let batch = 0; batch < maxBatches; batch += 1) {
    const changes = db.transaction(() => deleteBatch.run(cutoff, batchLimit).changes)();
    deleted += changes;
    if (changes < batchLimit) break;
    await yieldBetween();
  }
  return deleted;
}

function assertIdentifier(label, value) {
  if (typeof value !== "string" || !NAME_PATTERN.test(value)) {
    throw new Error(`Invalid ${label} for log retention`);
  }
}

/**
 * 创建日志保留期清理器。
 *
 * @param db better-sqlite3 实例
 * @param {object} options
 * @param {Array<{table: string, retentionDays: number, column?: string}>} options.targets
 * @param {number} [options.intervalMs] 周期清理间隔，默认 6 小时
 * @param {() => Date} [options.now] 时钟，默认取系统时间
 * @param {Function} [options.setTimer] 定时器实现，默认 setInterval（测试注入）
 * @param {Function} [options.clearTimer] 默认 clearInterval
 */
export function createLogRetentionSweeper(db, options) {
  const targets = options.targets;
  const intervalMs = Number.isFinite(options.intervalMs) && options.intervalMs > 0
    ? options.intervalMs
    : 6 * 3600 * 1000;
  const now = options.now ?? (() => new Date());
  const setTimer = options.setTimer ?? setInterval;
  const clearTimer = options.clearTimer ?? clearInterval;
  const state = {
    runs: 0,
    failures: 0,
    lastRunAt: null,
    lastDurationMs: null,
    lastError: null,
    deleted: Object.fromEntries(targets.map((target) => [target.table, 0])),
    stopped: false,
  };
  let timer = null;
  let running = false;

  async function runNow() {
    const report = { deleted: Object.fromEntries(targets.map((target) => [target.table, 0])), failures: 0, skipped: false };
    if (running) {
      report.skipped = true;
      return report;
    }
    running = true;
    const startedAt = now().getTime();
    try {
      for (const target of targets) {
        try {
          report.deleted[target.table] = await deleteExpiredRows(
            db,
            {
            table: target.table,
            column: target.column,
            retentionDays: target.retentionDays,
            unit: target.unit ?? null,
            now: () => now(),
            beforeDelete: target.beforeDelete ?? null,
          },
          );
        } catch (error) {
          // 单张表失败不牵连其他表；原因只留受控描述，不打印 message。
          report.failures += 1;
          state.failures += 1;
          state.lastError = `${target.table}: ${describeError(error)}`;
          console.warn(`[LogRetention] 清理 ${target.table} 失败: ${describeError(error)}`);
        }
        state.deleted[target.table] += report.deleted[target.table];
      }
    } finally {
      running = false;
      state.runs += 1;
      state.lastRunAt = now().toISOString();
      state.lastDurationMs = now().getTime() - startedAt;
    }
    return report;
  }

  /** 启动：立即清一次，并注册周期清理。重复调用不叠加定时器。 */
  function start() {
    if (timer !== null || state.stopped) return;
    setImmediate(() => {
      void runNow();
    });
    timer = setTimer(() => {
      void runNow();
    }, intervalMs);
    timer?.unref?.(); // 周期清理不阻止进程退出
  }

  /** 停止：清掉周期定时器，幂等。 */
  function stop() {
    state.stopped = true;
    if (timer !== null) {
      clearTimer(timer);
      timer = null;
    }
  }

  function stats() {
    return { ...state, deleted: { ...state.deleted } };
  }

  return { runNow, start, stop, stats };
}
