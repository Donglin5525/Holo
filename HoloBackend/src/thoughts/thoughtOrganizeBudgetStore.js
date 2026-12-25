import { shanghaiDateString } from "../usage/quotaPolicy.js";

/**
 * 想法自动整理 V2 费用台账（方案 §6.3）。
 *
 * 全后端第一个按人民币金额计量的预算组件：会员配额体系按「次数」计数，
 * 本模块按「金额」控制（单任务上限 + 计费主体日预算），单位为 micro-CNY
 * 整数（1 CNY = 1_000_000 micro），全程无浮点累加误差。
 *
 * 台账只存元数据：计费主体、随机操作 ID、尝试次数、预留/消耗金额与状态。
 * 不含正文、标签或模型结果（方案 §2.2）。
 *
 * 预留/结算协议：
 * - 每次上游调用前按保守估算预留（est），调用结束按实际 usage 结算（actual）；
 * - usage 丢失（上游结果未返回）按已预留上界计入，不当作免费重试；
 * - 进程崩溃留下的悬挂预留由 recoverStale 按上界转入已消耗。
 *
 * 尝试代次隔离（2026-12-21 后端深度排查与执行包 D1）：
 * 同一 operationId 在 90 秒保护期后可以被重开成新一次尝试。此前结算只按 operationId 找
 * 「正在运行的那一行」，旧尝试迟到的结算会把新尝试置为完成、按旧估算改新账
 * （实测：旧尝试预留 100 → 新尝试预留 100 → 旧尝试以 10 迟到 → 新尝试被置完成、已计 110）。
 * 现在 beginOperation 返回不可变句柄 { subjectId, operationId, dayKey, attempts }，
 * 追加预留 / 结算都必须带着调用开始时拿到的句柄，在同一事务里核对
 * 「主体 × 操作号 × 日账 × 代次 × 运行中」全部命中才动账；撤销的预留取库内真实累计值，
 * 不信任回调传入的估算。迟到、重复、旧代次、主体不符的写入口一律拒绝且不动账。
 */

const STALE_OPERATION_MS = 10 * 60 * 1000;
const IN_PROGRESS_GUARD_MS = 90 * 1000;
/** 单次恢复扫描最多处理的运行中行数（有界，避免大表长事务） */
const RECOVERY_BATCH_LIMIT = 200;

const MIGRATION_SQL = `
  CREATE TABLE IF NOT EXISTS thought_organize_budget (
    subject_id TEXT NOT NULL,
    day_key TEXT NOT NULL,
    committed_micro INTEGER NOT NULL DEFAULT 0,
    reserved_micro INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL DEFAULT (datetime('now')),
    PRIMARY KEY (subject_id, day_key)
  );
  CREATE TABLE IF NOT EXISTS thought_organize_operations (
    operation_id TEXT PRIMARY KEY,
    subject_id TEXT NOT NULL,
    day_key TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'running',
    attempts INTEGER NOT NULL DEFAULT 1,
    reserved_micro INTEGER NOT NULL DEFAULT 0,
    committed_micro INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_thought_organize_operations_running
    ON thought_organize_operations(status, updated_at);
`;

/** 被拒绝的写入口原因（受控枚举，进日志/统计；不含任何标识） */
export const BUDGET_WRITE_REJECTS = Object.freeze({
  NOT_FOUND: "not_found",
  NOT_RUNNING: "not_running",
  SUBJECT_MISMATCH: "subject_mismatch",
  DAY_MISMATCH: "day_mismatch",
  ATTEMPT_MISMATCH: "attempt_mismatch",
});

/** SQLite 的 datetime 文本形态（UTC、秒精度），与注入时钟对齐 */
const sqlUtc = (ms) => new Date(ms).toISOString().slice(0, 19).replace("T", " ");
const parseSqlUtc = (text) => Date.parse(`${String(text).replace(" ", "T")}Z`);

export function createThoughtOrganizeBudgetStore(db, options = {}) {
  if (db) {
    db.exec(MIGRATION_SQL);
  }

  const nowMs = options.now ?? (() => Date.now());
  // 被拒绝的写入口计数（只增，进程内）：回答「是否发生迟到结算被拒绝」
  const rejects = {
    not_found: 0, not_running: 0, subject_mismatch: 0, day_mismatch: 0, attempt_mismatch: 0,
  };

  function statements(db) {
    return {
      getOperation: db.prepare("SELECT * FROM thought_organize_operations WHERE operation_id = ?"),
      insertOperation: db.prepare(`
        INSERT INTO thought_organize_operations
          (operation_id, subject_id, day_key, status, attempts, reserved_micro, committed_micro, updated_at)
        VALUES (?, ?, ?, 'running', ?, ?, 0, ?)
        ON CONFLICT(operation_id) DO UPDATE SET
          subject_id = excluded.subject_id,
          day_key = excluded.day_key,
          status = 'running',
          attempts = excluded.attempts,
          reserved_micro = excluded.reserved_micro,
          committed_micro = 0,
          updated_at = excluded.updated_at
      `),
      // 带代次复核的条件更新：只有仍是本次尝试（代次相同）且仍在运行才命中
      updateOperationSettle: db.prepare(`
        UPDATE thought_organize_operations SET
          status = ?,
          reserved_micro = 0,
          committed_micro = committed_micro + ?,
          updated_at = ?
        WHERE operation_id = ? AND attempts = ? AND status = 'running'
      `),
      addOperationReserve: db.prepare(`
        UPDATE thought_organize_operations SET
          reserved_micro = reserved_micro + ?,
          updated_at = ?
        WHERE operation_id = ? AND attempts = ? AND status = 'running'
      `),
      getBudget: db.prepare(
        "SELECT committed_micro, reserved_micro FROM thought_organize_budget WHERE subject_id = ? AND day_key = ?",
      ),
      upsertBudgetReserve: db.prepare(`
        INSERT INTO thought_organize_budget (subject_id, day_key, reserved_micro, committed_micro, updated_at)
        VALUES (?, ?, ?, 0, ?)
        ON CONFLICT(subject_id, day_key) DO UPDATE SET
          reserved_micro = reserved_micro + excluded.reserved_micro,
          updated_at = excluded.updated_at
      `),
      settleBudget: db.prepare(`
        UPDATE thought_organize_budget SET
          reserved_micro = MAX(0, reserved_micro - ?),
          committed_micro = committed_micro + ?,
          updated_at = ?
        WHERE subject_id = ? AND day_key = ?
      `),
      listStaleOperations: db.prepare(`
        SELECT operation_id, subject_id, day_key, attempts, reserved_micro, updated_at
        FROM thought_organize_operations
        WHERE status = 'running' AND updated_at < ?
        ORDER BY updated_at
        LIMIT ?
      `),
      failStaleOperation: db.prepare(`
        UPDATE thought_organize_operations SET status = 'failed', updated_at = ? WHERE operation_id = ?
      `),
      countRunning: db.prepare(`
        SELECT COUNT(*) AS running, COALESCE(SUM(reserved_micro), 0) AS reserved, MIN(updated_at) AS oldest
        FROM thought_organize_operations WHERE status = 'running'
      `),
    };
  }

  const stmts = db ? statements(db) : null;

  /** 上海时区日窗口的 resetAt（次日 00:00 +08:00）。 */
  function resetAtForDayKey(dayKey) {
    const [year, month, day] = dayKey.split("-").map(Number);
    const next = new Date(Date.UTC(year, month - 1, day + 1));
    return `${next.toISOString().slice(0, 10)}T00:00:00+08:00`;
  }

  /**
   * 句柄：调用开始时拿到的尝试身份，之后每个异步闭包只捕获自己这一份。
   * 不可变；缺持久层（纯测试）时 dayKey 为 null、代次恒为 1，写入口直接放行。
   */
  function makeHandle({ subjectId, operationId, dayKey, attempts }) {
    return Object.freeze({ subjectId, operationId, dayKey, attempts });
  }

  /**
   * 开启（或重开）一个逻辑整理任务并完成首笔预留。
   * 返回：
   *   { allowed: true, dayKey, attempts, handle }
   *   { allowed: false, reason: "in_progress" }
   *   { allowed: false, reason: "budget_exceeded", resetAt, dailyBudgetMicro }
   */
  function beginOperation({ subjectId, operationId, estimateMicro, dailyBudgetMicro, now = nowMs() }) {
    const freeHandle = makeHandle({ subjectId, operationId, dayKey: null, attempts: 1 });
    if (!stmts) return { allowed: true, dayKey: null, attempts: 1, handle: freeHandle };
    const dayKey = shanghaiDateString(new Date(now));
    const existing = stmts.getOperation.get(operationId);

    if (existing) {
      const isLive = existing.status === "running"
        && now - parseSqlUtc(existing.updated_at) < IN_PROGRESS_GUARD_MS;
      if (isLive) {
        return { allowed: false, reason: "in_progress" };
      }
      if (existing.status === "running") {
        // 崩溃残留 / 超过保护期：悬挂预留按上界计入（记在它自己的主体与日账上），再允许重开
        carryStaleIntoCommitted(existing, now);
      }
    }

    const budget = stmts.getBudget.get(subjectId, dayKey)
      ?? { committed_micro: 0, reserved_micro: 0 };
    const totalAfterReserve = budget.committed_micro + budget.reserved_micro + estimateMicro;
    if (dailyBudgetMicro > 0 && totalAfterReserve > dailyBudgetMicro) {
      return {
        allowed: false,
        reason: "budget_exceeded",
        resetAt: resetAtForDayKey(dayKey),
        dailyBudgetMicro,
      };
    }

    const attempts = existing ? existing.attempts + 1 : 1;
    db.transaction(() => {
      stmts.upsertBudgetReserve.run(subjectId, dayKey, estimateMicro, sqlUtc(now));
      stmts.insertOperation.run(operationId, subjectId, dayKey, attempts, estimateMicro, sqlUtc(now));
    })();
    return { allowed: true, dayKey, attempts, handle: makeHandle({ subjectId, operationId, dayKey, attempts }) };
  }

  /** 悬挂的运行中尝试：reserved 转入 committed（按上界计费），状态落 failed。记在它自己的主体与日账上。 */
  function carryStaleIntoCommitted(existing, now = nowMs()) {
    if (existing.reserved_micro <= 0) {
      stmts.failStaleOperation.run(sqlUtc(now), existing.operation_id);
      return;
    }
    db.transaction(() => {
      stmts.settleBudget.run(existing.reserved_micro, existing.reserved_micro, sqlUtc(now), existing.subject_id, existing.day_key);
      stmts.updateOperationSettle.run("failed", existing.reserved_micro, sqlUtc(now), existing.operation_id, existing.attempts);
    })();
  }

  /**
   * 在同一事务里核对句柄并执行写账。返回 { ok: true, value } 或 { ok: false, reason }。
   * 任何一项不符都不动账，并计入拒绝计数。
   */
  function withRunningAttempt(handle, write) {
    if (!handle || typeof handle !== "object") {
      rejects.not_found += 1;
      return { ok: false, reason: BUDGET_WRITE_REJECTS.NOT_FOUND };
    }
    if (!stmts) return { ok: true, value: write(null) };
    return db.transaction(() => {
      const row = stmts.getOperation.get(handle.operationId);
      const reject = (reason) => {
        rejects[reason] += 1;
        return { ok: false, reason };
      };
      if (!row) return reject(BUDGET_WRITE_REJECTS.NOT_FOUND);
      if (row.status !== "running") return reject(BUDGET_WRITE_REJECTS.NOT_RUNNING);
      if (row.subject_id !== handle.subjectId) return reject(BUDGET_WRITE_REJECTS.SUBJECT_MISMATCH);
      if (row.day_key !== handle.dayKey) return reject(BUDGET_WRITE_REJECTS.DAY_MISMATCH);
      if (row.attempts !== handle.attempts) return reject(BUDGET_WRITE_REJECTS.ATTEMPT_MISMATCH);
      return { ok: true, value: write(row) };
    })();
  }

  /**
   * 结算一次尝试：撤销库内真实累计预留、计入 actual（actual 缺失时按预留上界计入）。
   * status: completed | failed。必须带 beginOperation 返回的句柄。
   * 返回 { ok: true, settledMicro } 或 { ok: false, reason }；重复结算与迟到结算均不动账。
   */
  function settleOperation({ handle, status, actualMicro, now = nowMs() }) {
    const result = withRunningAttempt(handle, (row) => {
      const reservedMicro = row ? row.reserved_micro : 0;
      const settleMicro = Number.isSafeInteger(actualMicro) && actualMicro >= 0 ? actualMicro : reservedMicro;
      if (row) {
        stmts.settleBudget.run(reservedMicro, settleMicro, sqlUtc(now), row.subject_id, row.day_key);
        const updated = stmts.updateOperationSettle.run(status, settleMicro, sqlUtc(now), row.operation_id, row.attempts);
        if (updated.changes !== 1) throw new Error("BUDGET_SETTLE_RACE");
      }
      return { settledMicro: settleMicro };
    });
    return result.ok ? { ok: true, settledMicro: result.value.settledMicro } : result;
  }

  /**
   * 追加预留（同一任务的后续阶段调用前）。必须带句柄；受日上限约束。
   * 返回 { ok: true } / { ok: false, reason: "budget_exceeded" } / { ok: false, reason: 写入口拒绝原因 }。
   */
  function reserveMore({ handle, estimateMicro, dailyBudgetMicro, now = nowMs() }) {
    const result = withRunningAttempt(handle, (row) => {
      if (!row) return { budgetExceeded: false };
      const budget = stmts.getBudget.get(row.subject_id, row.day_key)
        ?? { committed_micro: 0, reserved_micro: 0 };
      if (dailyBudgetMicro > 0 && budget.committed_micro + budget.reserved_micro + estimateMicro > dailyBudgetMicro) {
        return { budgetExceeded: true };
      }
      stmts.upsertBudgetReserve.run(row.subject_id, row.day_key, estimateMicro, sqlUtc(now));
      const updated = stmts.addOperationReserve.run(estimateMicro, sqlUtc(now), row.operation_id, row.attempts);
      if (updated.changes !== 1) throw new Error("BUDGET_RESERVE_RACE");
      return { budgetExceeded: false };
    });
    if (!result.ok) return result;
    return result.value.budgetExceeded ? { ok: false, reason: "budget_exceeded" } : { ok: true };
  }

  /**
   * 恢复悬挂预留：把超过 staleMs 仍在运行的操作按上界转入已消耗。
   * 有界批量（limit）、可重复调用；返回本次处理的行数。启动即扫、之后低频扫由调用方驱动。
   * 仍在有效执行的任务靠 updated_at 续命（追加预留会刷新），不会被误回收。
   */
  function recoverStale({ staleMs = STALE_OPERATION_MS, limit = RECOVERY_BATCH_LIMIT, now = nowMs() } = {}) {
    if (!stmts) return 0;
    const rows = stmts.listStaleOperations.all(sqlUtc(now - staleMs), limit);
    for (const row of rows) {
      carryStaleIntoCommitted(row, now);
    }
    return rows.length;
  }

  /** 运行中预留快照（无标识）：数量、合计、最老年龄，用于发现长期悬挂的预算 */
  function runningSnapshot({ now = nowMs() } = {}) {
    if (!stmts) return { running: 0, reservedMicro: 0, oldestAgeMs: 0 };
    const row = stmts.countRunning.get();
    return {
      running: row.running,
      reservedMicro: row.reserved,
      oldestAgeMs: row.oldest ? Math.max(now - parseSqlUtc(row.oldest), 0) : 0,
    };
  }

  /** 写入口拒绝计数（进程内累计） */
  function rejectStats() {
    return { ...rejects };
  }

  function dailySnapshot(subjectId, now = nowMs()) {
    if (!stmts) return { committedMicro: 0, reservedMicro: 0 };
    const dayKey = shanghaiDateString(new Date(now));
    const budget = stmts.getBudget.get(subjectId, dayKey)
      ?? { committed_micro: 0, reserved_micro: 0 };
    return {
      dayKey,
      committedMicro: budget.committed_micro,
      reservedMicro: budget.reserved_micro,
      resetAt: resetAtForDayKey(dayKey),
    };
  }

  return {
    beginOperation,
    reserveMore,
    settleOperation,
    recoverStale,
    dailySnapshot,
    runningSnapshot,
    rejectStats,
  };
}
