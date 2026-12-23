import { randomUUID } from "node:crypto";

import {
  ASR_MAX_SECONDS,
  CREDIT_RULES_V2,
  QUOTA_TYPES,
  creditCostForAction,
  getCreditPoolRule,
  getLegacyQuotaRule,
  getQuotaRule,
  quotaPeriodForDate,
} from "./quotaPolicy.js";

const DAY_MS = 24 * 60 * 60 * 1000;

export function createQuotaActionLedgerStore(
  db,
  {
    now = () => new Date(),
    reservationTtlMs = 15 * 60 * 1000,
    replayGraceMs = 10 * 60 * 1000,
    // 积分规则 v2 按稳定主体开启：返回 null = 该主体沿用 v1（原上限、余额不够全价即拒绝、无赠分）
    rulesFor = () => null,
  } = {},
) {
  const getAction = db.prepare(`
    SELECT status, updated_at_ms, cost, tier, grant_key FROM quota_action_ledger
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
      created_at_ms, updated_at_ms, cost, grant_key, owner_token
    ) VALUES (?, ?, ?, ?, ?, 'reserved', ?, ?, ?, ?, ?)
  `);
  const commitReserved = db.prepare(`
    UPDATE quota_action_ledger SET status = 'committed', updated_at_ms = ?
    WHERE subject_id = ? AND quota_type = ? AND period_key = ? AND action_id = ?
      AND status = 'reserved'
  `);
  const setCost = db.prepare(`
    UPDATE quota_action_ledger SET cost = ?, updated_at_ms = ?
    WHERE subject_id = ? AND quota_type = ? AND period_key = ? AND action_id = ?
  `);
  // 归属标记：带 ownerToken 的释放只删自己落的那一笔预留；不带（旧调用方 / 存量行 / 重复请求）不校验
  const releaseReserved = db.prepare(`
    DELETE FROM quota_action_ledger
    WHERE subject_id = ? AND quota_type = ? AND period_key = ?
      AND action_id = ? AND status = 'reserved'
      AND (? IS NULL OR owner_token IS NULL OR owner_token = ?)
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
  // 体验积分：赠分记录（一键一次）与流水（随操作预留、提交、释放）。参数顺序：主体、类型、当前时间，重复四组
  const trialBalances = db.prepare(`
    SELECT
      (SELECT COALESCE(SUM(amount), 0) FROM quota_grants
        WHERE grant_key = ? AND kind = ? AND expires_at_ms > ?) AS issued,
      (SELECT MIN(expires_at_ms) FROM quota_grants
        WHERE grant_key = ? AND kind = ? AND expires_at_ms > ?) AS expires_at_ms,
      (SELECT COALESCE(SUM(p.amount), 0) FROM quota_trial_parts p
        JOIN quota_grants g ON g.grant_key = p.grant_key AND g.kind = ?
        WHERE p.grant_key = ? AND p.status = 'committed' AND g.expires_at_ms > ?) AS committed,
      (SELECT COALESCE(SUM(p.amount), 0) FROM quota_trial_parts p
        JOIN quota_grants g ON g.grant_key = p.grant_key AND g.kind = ?
        WHERE p.grant_key = ? AND p.status = 'reserved' AND g.expires_at_ms > ?) AS reserved
  `);
  const insertTrialPart = db.prepare(`
    INSERT INTO quota_trial_parts (grant_key, period_key, action_id, amount, status, updated_at_ms)
    VALUES (?, ?, ?, ?, 'reserved', ?)
  `);
  const getTrialPart = db.prepare(`
    SELECT amount FROM quota_trial_parts
    WHERE grant_key = ? AND period_key = ? AND action_id = ?
  `);
  const commitTrialPart = db.prepare(`
    UPDATE quota_trial_parts SET status = 'committed', updated_at_ms = ?
    WHERE grant_key = ? AND period_key = ? AND action_id = ? AND status = 'reserved'
  `);
  const touchTrialPart = db.prepare(`
    UPDATE quota_trial_parts SET updated_at_ms = ?
    WHERE grant_key = ? AND period_key = ? AND action_id = ? AND status = 'reserved'
  `);
  const setTrialPartAmount = db.prepare(`
    UPDATE quota_trial_parts SET amount = ?
    WHERE grant_key = ? AND period_key = ? AND action_id = ?
  `);
  const releaseTrialParts = db.prepare(`
    DELETE FROM quota_trial_parts WHERE grant_key = ? AND period_key = ? AND action_id = ?
  `);
  const purgeStaleTrialParts = db.prepare(`
    DELETE FROM quota_trial_parts WHERE status = 'reserved' AND updated_at_ms < ?
  `);
  const insertGrant = db.prepare(`
    INSERT OR IGNORE INTO quota_grants (grant_key, kind, amount, issued_at_ms, expires_at_ms, source_action_id)
    VALUES (?, ?, ?, ?, ?, ?)
  `);
  const resetTrialParts = db.prepare(`DELETE FROM quota_trial_parts WHERE grant_key = ?`);
  const resetGrants = db.prepare(`DELETE FROM quota_grants WHERE grant_key = ?`);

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
    // 赠分主体：默认就是额度主体；有关联账号时由调用方传入，让关联设备共享一份赠分
    const grantKey = input.grantKey ?? input.subjectId;
    const rules = rulesFor({ subjectId: input.subjectId, grantKey, tier }) ?? null;
    return {
      ...input,
      tier,
      mode,
      grantKey,
      rules,
      poolQuotaType: QUOTA_TYPES.credits,
      poolRule: {
        limit: rules ? (tier === "plus" ? poolRule.limit : rules.freeLimit) : poolRule.limit,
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

  /**
   * 结算类操作（提交、释放、续期）必须带上预留时锁定的原周期。
   * 按提交当时的时间另找一行，会把跨月完成的操作算进新月，或在原周期留下永久悬挂的预留。
   */
  function settledIdentityOf(input) {
    if (typeof input.periodKey !== "string" || !input.periodKey) {
      throw new Error("Quota settlement requires the periodKey locked at reservation");
    }
    return identityOf(input);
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
      reserved,
      resetAt: value.resetAt,
      maxSeconds: value.poolRule.maxSeconds ?? null,
    };
  }

  /** 体验积分余额 + 跨池合计。只统计尚未到期的赠分：过期后剩余部分不可用。 */
  function creditBalances(value) {
    const atMs = now().getTime();
    const monthly = poolSnapshot(value);
    const grantKind = CREDIT_RULES_V2.firstCapGrant.kind;
    const trial = trialBalances.get(
      value.grantKey, grantKind, atMs,
      value.grantKey, grantKind, atMs,
      grantKind, value.grantKey, atMs,
      grantKind, value.grantKey, atMs,
    ) ?? {};
    const issued = Number(trial.issued ?? 0);
    const used = Number(trial.committed ?? 0);
    const reserved = Number(trial.reserved ?? 0);
    const expiresAtMs = trial.expires_at_ms === null || trial.expires_at_ms === undefined
      ? null
      : Number(trial.expires_at_ms);
    return {
      monthly,
      trial: {
        limit: issued,
        used,
        remaining: Math.max(issued - used, 0),
        available: Math.max(issued - used - reserved, 0),
        reserved,
        expiresAt: expiresAtMs === null ? null : new Date(expiresAtMs).toISOString(),
      },
    };
  }

  function balanceFields(balances, value) {
    return {
      trial: balances.trial,
      totalAvailable: balances.monthly.available + balances.trial.available,
      pending: balances.monthly.reserved + balances.trial.reserved,
      rulesVersion: value.rules?.rulesVersion ?? 1,
    };
  }

  function compatibleSnapshot(input) {
    const value = normalizePoolIdentity(input);
    if (value.mode === "legacy") return poolSnapshot(value);
    const balances = creditBalances(value);
    const pool = balances.monthly;
    if (value.quotaType === QUOTA_TYPES.credits) return { ...pool, ...balanceFields(balances, value) };
    const unitCost = creditCostForAction(value.quotaType);
    const limit = Math.floor(pool.limit / unitCost);
    const remaining = Math.floor(pool.remaining / unitCost);
    const available = Math.floor(pool.available / unitCost);
    return {
      quotaType: value.quotaType,
      tier: value.tier,
      period: pool.period,
      periodKey: pool.periodKey,
      limit,
      used: Math.max(limit - remaining, 0),
      remaining,
      available,
      resetAt: pool.resetAt,
      maxSeconds: value.quotaType === QUOTA_TYPES.asr ? ASR_MAX_SECONDS[value.tier] : null,
      ...balanceFields(balances, value),
    };
  }

  /**
   * 受理时把一次操作的扣分上限分摊到各池。余额为正就做完这一次：实扣不超过可用余额；
   * 先到期的先花，同一时刻到期先用体验积分。
   */
  function allocateCharge(price, balances) {
    const pools = [
      { name: "trial", available: balances.trial.available, expiresAtMs: Date.parse(balances.trial.expiresAt) },
      { name: "monthly", available: balances.monthly.available, expiresAtMs: Date.parse(balances.monthly.resetAt) },
    ].sort((a, b) => a.expiresAtMs - b.expiresAtMs || (a.name === "trial" ? -1 : 1));
    const parts = { monthly: 0, trial: 0 };
    let remaining = Math.min(price, balances.monthly.available + balances.trial.available);
    for (const pool of pools) {
      const take = Math.min(remaining, pool.available);
      parts[pool.name] = take;
      remaining -= take;
    }
    return { cost: parts.monthly + parts.trial, parts };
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
      const baseActionId = namespacedActionId(value.mode, value.quotaType, input.actionId);
      const asrMaxSeconds =
        value.quotaType === QUOTA_TYPES.asr
          ? (value.poolRule.maxSeconds ?? ASR_MAX_SECONDS[value.tier])
          : null;
      const identity = { subjectId: value.subjectId, quotaType: value.quotaType, poolQuotaType: value.poolQuotaType, mode: value.mode };

      const attemptReserve = db.transaction(() => {
        const staleBefore = now().getTime() - reservationTtlMs;
        purgeStale.run(staleBefore);
        purgeStaleTrialParts.run(staleBefore);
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
              ...(value.mode === "credits" ? { ...snap, ...balanceFields(creditBalances(value), value) } : snap),
              ...identity,
              actionId,
              cost: existing.cost ?? effectiveCost,
              allowed: true,
              duplicate: true,
              status: existing.status,
              maxSeconds: asrMaxSeconds,
            };
          }
          actionId = `${baseActionId}#${attempt}`;
        }

        if (value.mode === "credits") {
          const before = creditBalances(value);
          // v1：余额不够全价就拒绝。v2「最后一笔保护」：余额为正就做完这一次。
          const protectedRun = value.rules !== null;
          const totalAvailable = before.monthly.available + before.trial.available;
          if (totalAvailable <= 0 || (!protectedRun && before.monthly.available < effectiveCost)) {
            return {
              ...before.monthly,
              ...balanceFields(before, value),
              ...identity,
              actionId,
              allowed: false,
              reason: "quota_exceeded",
              maxSeconds: asrMaxSeconds,
            };
          }
          const allocation = protectedRun
            ? allocateCharge(effectiveCost, before)
            : { cost: effectiveCost, parts: { monthly: effectiveCost, trial: 0 } };
          const timestamp = now().getTime();
          const ownerToken = randomUUID();
          insertReserved.run(
            value.subjectId,
            value.poolQuotaType,
            value.periodKey,
            actionId,
            value.tier,
            timestamp,
            timestamp,
            allocation.parts.monthly,
            value.grantKey,
            ownerToken,
          );
          if (allocation.parts.trial > 0) {
            insertTrialPart.run(value.grantKey, value.periodKey, actionId, allocation.parts.trial, timestamp);
          }
          const after = creditBalances(value);
          return {
            ...after.monthly,
            ...balanceFields(after, value),
            ...identity,
            actionId,
            grantKey: value.grantKey,
            cost: allocation.cost,
            listPrice: effectiveCost,
            waived: effectiveCost - allocation.cost,
            trialPart: allocation.parts.trial,
            allowed: true,
            duplicate: false,
            status: "reserved",
            maxSeconds: asrMaxSeconds,
            // 本次预留的归属标记：结算与释放时带回，重复的迟到调用删不掉别人的预留
            ownerToken,
          };
        }

        const before = poolSnapshot(value);
        if (before.available < effectiveCost) {
          return { ...before, ...identity, actionId, allowed: false, reason: "quota_exceeded", maxSeconds: asrMaxSeconds };
        }

        const timestamp = now().getTime();
        const ownerToken = randomUUID();
        insertReserved.run(
          value.subjectId,
          value.poolQuotaType,
          value.periodKey,
          actionId,
          value.tier,
          timestamp,
          timestamp,
          effectiveCost,
          null,
          ownerToken,
        );
        return {
          ...poolSnapshot(value),
          ...identity,
          actionId,
          cost: effectiveCost,
          allowed: true,
          duplicate: false,
          status: "reserved",
          maxSeconds: asrMaxSeconds,
          // 本次预留的归属标记：结算与释放时带回，重复的迟到调用删不掉别人的预留
          ownerToken,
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

    /**
     * 成功结算：预留行转已提交，返回是否真的提交了。
     * 实扣可小于预留（按分钟计费的语音按实际时长）；差额不算消费。
     * 账本行可能已被当作过期清理或已释放，此时如实报告，不另起一笔。
     */
    settle(input, { actualCost = null } = {}) {
      const { value, periodKey, actionId } = settledIdentityOf(input);
      return db.transaction(() => {
        const timestamp = now().getTime();
        const row = getAction.get(value.subjectId, value.poolQuotaType, periodKey, actionId);
        const grantKey = row?.grant_key ?? value.grantKey;
        const changes = commitReserved.run(timestamp, value.subjectId, value.poolQuotaType, periodKey, actionId).changes;
        commitTrialPart.run(timestamp, grantKey, periodKey, actionId);
        if (changes !== 1) {
          return { status: row ? "already_committed" : "absent", committed: false, grant: null };
        }

        const reservedTrial = getTrialPart.get(grantKey, periodKey, actionId)?.amount ?? 0;
        let monthlyCost = row.cost;
        let trialCost = reservedTrial;
        if (Number.isInteger(actualCost) && actualCost >= 0 && actualCost < monthlyCost + trialCost) {
          // 释放差额：先退月额度，再退体验积分（体验积分有到期日，尽量留到后面花）
          const refund = row.cost + reservedTrial - actualCost;
          const refundMonthly = Math.min(refund, row.cost);
          monthlyCost = row.cost - refundMonthly;
          trialCost = reservedTrial - (refund - refundMonthly);
          if (refundMonthly > 0) setCost.run(monthlyCost, timestamp, value.subjectId, value.poolQuotaType, periodKey, actionId);
          if (trialCost !== reservedTrial) setTrialPartAmount.run(trialCost, grantKey, periodKey, actionId);
        }

        let grant = null;
        if (value.rules && row.tier === "free" && monthlyCost > 0) {
          const used = Number(countByStatus.get(value.subjectId, value.poolQuotaType, periodKey)?.committed ?? 0);
          const limit = value.rules.freeLimit;
          // 只看已结算用量：这次提交让本周期月额度从「还有」变成「正好用完」才触发赠分
          if (used - monthlyCost < limit && used >= limit) {
            const rule = value.rules.firstCapGrant;
            const inserted = insertGrant.run(
              grantKey,
              rule.kind,
              rule.amount,
              timestamp,
              timestamp + rule.ttlMs,
              actionId,
            ).changes;
            grant = {
              issued: inserted === 1,
              amount: rule.amount,
              expiresAt: new Date(timestamp + rule.ttlMs).toISOString(),
            };
          }
        }
        return { status: "committed", committed: true, grant, charged: monthlyCost + trialCost };
      })();
    },

    commit(input) {
      this.settle(input);
      return compatibleSnapshot(input);
    },

    /**
     * 云任务结算用：提交并如实报告是否真的提交了。预留可能在执行途中被当作过期清理
     * （预留保留期 15 分钟）或被释放，此时更新 0 行——不能把「没更新」也算成功。
     */
    commitChecked(input, options) {
      const outcome = this.settle(input, options);
      return { committed: outcome.committed, status: outcome.status, grant: outcome.grant, charged: outcome.charged };
    },

    /** 预留续期：长任务的预留不该在执行途中被当作过期清掉；预留已不在则返回 false */
    touch(input) {
      const { value, periodKey, actionId } = settledIdentityOf(input);
      return db.transaction(() => {
        const timestamp = now().getTime();
        const row = getAction.get(value.subjectId, value.poolQuotaType, periodKey, actionId);
        if (touchReserved.run(timestamp, value.subjectId, value.poolQuotaType, periodKey, actionId).changes !== 1) {
          return false;
        }
        touchTrialPart.run(timestamp, row?.grant_key ?? value.grantKey, periodKey, actionId);
        return true;
      })();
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
      this.releaseChecked(input);
      return compatibleSnapshot(input);
    },

    /**
     * 释放预留并如实报告结果（2026-12-22 P1-02）：
     * released = 本次真的删掉了预留；already_committed = 已成功结算过，不动；
     * absent = 预留已不在（过期清理 / 早已释放）；foreign = 这笔预留属于别的执行者，不动。
     */
    releaseChecked(input) {
      const { value, periodKey, actionId } = settledIdentityOf(input);
      const ownerToken = typeof input.ownerToken === "string" && input.ownerToken ? input.ownerToken : null;
      return db.transaction(() => {
        const row = getAction.get(value.subjectId, value.poolQuotaType, periodKey, actionId);
        const grantKey = row?.grant_key ?? value.grantKey;
        const changes = releaseReserved.run(value.subjectId, value.poolQuotaType, periodKey, actionId, ownerToken, ownerToken).changes;
        if (changes === 1) releaseTrialParts.run(grantKey, periodKey, actionId);
        if (changes === 1) return { status: "released", released: true };
        if (!row) return { status: "absent", released: false };
        if (row.status === "committed") return { status: "already_committed", released: false };
        return { status: "foreign", released: false };
      })();
    },

    reset(subjectId) {
      return db.transaction(() => {
        resetTrialParts.run(subjectId);
        resetGrants.run(subjectId);
        return resetSubject.run(subjectId).changes;
      })();
    },
  };
}
