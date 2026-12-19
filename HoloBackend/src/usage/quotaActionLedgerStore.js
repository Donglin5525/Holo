import {
  ASR_MAX_SECONDS,
  QUOTA_TYPES,
  creditCostForAction,
  getCreditPoolRule,
  getLegacyQuotaRule,
  getQuotaRule,
  quotaPeriodForDate,
} from "./quotaPolicy.js";

export function createQuotaActionLedgerStore(
  db,
  { now = () => new Date(), reservationTtlMs = 15 * 60 * 1000, replayGraceMs = 10 * 60 * 1000 } = {},
) {
  const getAction = db.prepare(`
    SELECT status, updated_at_ms, cost FROM quota_action_ledger
    WHERE subject_id = ? AND quota_type = ? AND period_key = ? AND action_id = ?
  `);
  const countByStatus = db.prepare(`
    SELECT
      SUM(CASE WHEN status = 'committed' THEN cost ELSE 0 END) AS committed,
      SUM(CASE WHEN status = 'reserved' THEN cost ELSE 0 END) AS reserved
    FROM quota_action_ledger
    WHERE subject_id = ? AND quota_type = ? AND period_key = ?
  `);
  const insertReserved = db.prepare(`
    INSERT INTO quota_action_ledger (
      subject_id, quota_type, period_key, action_id, tier, status,
      created_at_ms, updated_at_ms, cost
    ) VALUES (?, ?, ?, ?, ?, 'reserved', ?, ?, ?)
  `);
  const commitReserved = db.prepare(`
    UPDATE quota_action_ledger SET status = 'committed', updated_at_ms = ?
    WHERE subject_id = ? AND quota_type = ? AND period_key = ? AND action_id = ?
  `);
  const releaseReserved = db.prepare(`
    DELETE FROM quota_action_ledger
    WHERE subject_id = ? AND quota_type = ? AND period_key = ?
      AND action_id = ? AND status = 'reserved'
  `);
  const purgeStale = db.prepare(`
    DELETE FROM quota_action_ledger WHERE status = 'reserved' AND updated_at_ms < ?
  `);
  const resetSubject = db.prepare(`DELETE FROM quota_action_ledger WHERE subject_id = ?`);
  // 云任务结算用（D1）：预留续期、按动作号查证、带行数核对的提交
  const touchReserved = db.prepare(`
    UPDATE quota_action_ledger SET updated_at_ms = ?
    WHERE subject_id = ? AND quota_type = ? AND period_key = ? AND action_id = ? AND status = 'reserved'
  `);
  const findActionRows = db.prepare(`
    SELECT subject_id, quota_type, period_key, action_id, tier, status, cost
    FROM quota_action_ledger
    WHERE action_id IN (?, ?) AND (? IS NULL OR subject_id = ?)
  `);

  function resolveMode(input) {
    return input?.mode === "legacy" ? "legacy" : "credits";
  }

  function normalizePoolIdentity(input) {
    const tier = input.tier === "plus" ? "plus" : "free";
    const mode = resolveMode(input);
    if (mode === "legacy") {
      const legacyRule = getLegacyQuotaRule(tier, input.quotaType);
      const period = quotaPeriodForDate(now(), legacyRule.period);
      return {
        ...input,
        tier,
        mode,
        poolQuotaType: input.quotaType,
        poolRule: {
          limit: legacyRule.limit,
          period: legacyRule.period,
          maxSeconds: legacyRule.maxSeconds ?? null,
        },
        ...period,
      };
    }
    // 校验 quotaType 合法性（未知动作直接抛错）
    getQuotaRule(tier, input.quotaType);
    const poolRule = getCreditPoolRule(tier);
    const period = quotaPeriodForDate(now(), poolRule.period);
    return {
      ...input,
      tier,
      mode,
      poolQuotaType: QUOTA_TYPES.credits,
      poolRule: {
        limit: poolRule.limit,
        period: poolRule.period,
        maxSeconds: null,
      },
      ...period,
    };
  }

  /**
   * 台账行的身份（主体、池、周期、动作号）。周期优先取预留时记下的 periodKey：
   * 预留与提交可能隔着一次跨月（长任务、重启恢复），按提交当时的时间重算周期会找错行，
   * 扣费落空或另起一笔。传入对象没有 periodKey（其他调用方的旧写法）才按当前时间算。
   */
  function identityOf(input) {
    const value = normalizePoolIdentity(input);
    const periodKey = typeof input.periodKey === "string" && input.periodKey
      ? input.periodKey
      : value.periodKey;
    const actionId = namespacedActionId(value.mode, value.quotaType, input.actionId);
    return { value, periodKey, actionId };
  }

  function namespacedActionId(mode, quotaType, rawActionId) {
    const base = String(rawActionId ?? "");
    if (mode === "legacy" || !quotaType || quotaType === QUOTA_TYPES.credits) return base;
    const prefix = `${quotaType}:`;
    return base.startsWith(prefix) ? base : `${prefix}${base}`;
  }

  function poolSnapshot(value) {
    const row = countByStatus.get(value.subjectId, value.poolQuotaType, value.periodKey) ?? {};
    const used = Number(row.committed ?? 0);
    const reserved = Number(row.reserved ?? 0);
    return {
      quotaType: value.poolQuotaType,
      tier: value.tier,
      period: value.poolRule.period,
      periodKey: value.periodKey,
      limit: value.poolRule.limit,
      used,
      remaining: Math.max(value.poolRule.limit - used, 0),
      available: Math.max(value.poolRule.limit - used - reserved, 0),
      resetAt: value.resetAt,
      maxSeconds: value.poolRule.maxSeconds ?? null,
    };
  }

  function compatibleSnapshot(input) {
    const value = normalizePoolIdentity(input);
    const pool = poolSnapshot(value);
    if (value.mode === "legacy" || value.quotaType === QUOTA_TYPES.credits) {
      return pool;
    }
    const unitCost = creditCostForAction(value.quotaType);
    const limit = Math.floor(pool.limit / unitCost);
    const remaining = Math.floor(pool.remaining / unitCost);
    const available = Math.floor(pool.available / unitCost);
    const used = Math.max(limit - remaining, 0);
    return {
      quotaType: value.quotaType,
      tier: value.tier,
      period: pool.period,
      periodKey: pool.periodKey,
      limit,
      used,
      remaining,
      available,
      resetAt: pool.resetAt,
      maxSeconds: value.quotaType === QUOTA_TYPES.asr ? ASR_MAX_SECONDS[value.tier] : null,
    };
  }

  return {
    peek(input) {
      return compatibleSnapshot(input);
    },

    reserve(input, { originalPeriod = null } = {}) {
      const value = normalizePoolIdentity(input);
      // 仅内部恢复路径可指定原周期。普通请求的周期始终从服务端时钟推导。
      if (originalPeriod) value.periodKey = originalPeriod;
      const effectiveCost =
        value.mode === "legacy"
          ? 1
          : Number.isInteger(input.cost) && input.cost > 0
            ? input.cost
            : creditCostForAction(value.quotaType, { durationSeconds: input.durationSeconds ?? null });
      const baseActionId = namespacedActionId(value.mode, value.quotaType, value.actionId);

      const attemptReserve = db.transaction(() => {
        purgeStale.run(now().getTime() - reservationTtlMs);
        let actionId = baseActionId;
        for (let attempt = 1; ; attempt += 1) {
          const existing = getAction.get(
            value.subjectId,
            value.poolQuotaType,
            value.periodKey,
            actionId,
          );
          if (!existing) break;
          // 原动作已经提交时禁止沿用普通请求的宽限期规则派生第二笔。
          if (originalPeriod && existing.status === "committed") {
            return { allowed: false, reason: "already_committed" };
          }
          const baseId = attempt === 1;
          const freshCommit =
            baseId &&
            existing.status === "committed" &&
            now().getTime() - existing.updated_at_ms <= replayGraceMs;
          if (baseId && (existing.status === "reserved" || freshCommit)) {
            const snap = poolSnapshot(value);
            return {
              ...snap,
              subjectId: value.subjectId,
              quotaType: value.quotaType,
              poolQuotaType: value.poolQuotaType,
              mode: value.mode,
              actionId,
              cost: existing.cost ?? effectiveCost,
              allowed: true,
              duplicate: true,
              status: existing.status,
              maxSeconds:
                value.quotaType === QUOTA_TYPES.asr
                  ? (value.poolRule.maxSeconds ?? ASR_MAX_SECONDS[value.tier])
                  : null,
            };
          }
          actionId = `${baseActionId}#${attempt}`;
        }

        const before = poolSnapshot(value);
        if (before.available < effectiveCost) {
          return {
            ...before,
            subjectId: value.subjectId,
            quotaType: value.quotaType,
            poolQuotaType: value.poolQuotaType,
            mode: value.mode,
            actionId,
            allowed: false,
            reason: "quota_exceeded",
            maxSeconds:
              value.quotaType === QUOTA_TYPES.asr
                ? (value.poolRule.maxSeconds ?? ASR_MAX_SECONDS[value.tier])
                : null,
          };
        }

        const timestamp = now().getTime();
        insertReserved.run(
          value.subjectId,
          value.poolQuotaType,
          value.periodKey,
          actionId,
          value.tier,
          timestamp,
          timestamp,
          effectiveCost,
        );
        const after = poolSnapshot(value);
        return {
          ...after,
          subjectId: value.subjectId,
          quotaType: value.quotaType,
          poolQuotaType: value.poolQuotaType,
          mode: value.mode,
          actionId,
          cost: effectiveCost,
          allowed: true,
          duplicate: false,
          status: "reserved",
          maxSeconds:
            value.quotaType === QUOTA_TYPES.asr
              ? (value.poolRule.maxSeconds ?? ASR_MAX_SECONDS[value.tier])
              : null,
        };
      });

      for (let retry = 0; ; retry += 1) {
        try {
          return attemptReserve();
        } catch (error) {
          if (retry >= 2 || !/^UNIQUE constraint/i.test(String(error?.message))) throw error;
        }
      }
    },

    commit(input) {
      const { value, periodKey, actionId } = identityOf(input);
      commitReserved.run(now().getTime(), value.subjectId, value.poolQuotaType, periodKey, actionId);
      return compatibleSnapshot(input);
    },

    /**
     * 云任务结算用：提交并如实报告是否真的提交了。预留可能在执行途中被当作过期清理
     * （预留保留期 15 分钟）或被释放，此时 commit 更新 0 行——不能把「没更新」也算成功。
     */
    commitChecked(input) {
      const { value, periodKey, actionId } = identityOf(input);
      const changes = commitReserved.run(now().getTime(), value.subjectId, value.poolQuotaType, periodKey, actionId).changes;
      return { committed: changes === 1 };
    },

    /** 预留续期：长任务的预留不该在执行途中被当作过期清掉；预留已不在则返回 false */
    touch(input) {
      const { value, periodKey, actionId } = identityOf(input);
      return touchReserved.run(now().getTime(), value.subjectId, value.poolQuotaType, periodKey, actionId).changes === 1;
    },

    /**
     * 按动作号查台账（跨模式、跨池）。重启恢复时据此复原任务的额度模式：
     * 查不到 = 这个任务从未扣过费；查到已提交 = 已经扣过，不得再扣第二次。
     */
    findByAction({ actionId, quotaType, subjectId = null }) {
      const base = String(actionId ?? "");
      // 参数顺序对应 SQL 里的占位符：两种动作号写法，再是可选的主体过滤
      return findActionRows.all(base, `${quotaType}:${base}`, subjectId, subjectId);
    },

    /**
     * 预留已丢失时的补结算：按原身份重新预留并提交。额度不够则如实返回未结算
     * （由调用方回滚，不换池也不推送成功）。
     */
    settleMissing(input) {
      const reservation = this.reserve(input, { originalPeriod: input.periodKey });
      if (!reservation.allowed) return { settled: false, reason: reservation.reason ?? "quota_exceeded" };
      return { settled: this.commitChecked(reservation).committed };
    },

    release(input) {
      const { value, periodKey, actionId } = identityOf(input);
      releaseReserved.run(value.subjectId, value.poolQuotaType, periodKey, actionId);
      return compatibleSnapshot(input);
    },

    reset(subjectId) {
      return resetSubject.run(subjectId).changes;
    },
  };
}
