/**
 * 订阅权益存储。
 *
 * 两层数据：
 * - subscription_chain_states：每台设备每条购买链（环境 + originalTransactionId）一行，
 *   是比较新旧交易的依据。同一笔购买里，交易的新旧只看苹果签名过的购买时间
 *   （purchaseDate），不看请求抵达顺序，也不只看到期日。
 * - subscription_entitlements：设备当前生效的那一条，由链记录推导，供既有读取方使用。
 *
 * 2026-12-22 P1-01：此前按设备单行「后到覆盖先到」，续费后旧交易延迟到达会把
 * Plus 从有效变成无效。
 */

export function createEntitlementStore(db, { now = () => new Date() } = {}) {
  const getStatement = db.prepare(`
    SELECT tier, product_id, original_transaction_id, latest_transaction_id,
           environment, expires_at, revoked_at
    FROM subscription_entitlements
    WHERE device_id = ?
  `);
  const upsertStatement = db.prepare(`
    INSERT INTO subscription_entitlements (
      device_id, tier, product_id, original_transaction_id, latest_transaction_id,
      environment, expires_at, revoked_at, purchase_date, updated_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP)
    ON CONFLICT(device_id) DO UPDATE SET
      tier = excluded.tier,
      product_id = excluded.product_id,
      original_transaction_id = excluded.original_transaction_id,
      latest_transaction_id = excluded.latest_transaction_id,
      environment = excluded.environment,
      expires_at = excluded.expires_at,
      revoked_at = excluded.revoked_at,
      purchase_date = excluded.purchase_date,
      updated_at = CURRENT_TIMESTAMP
  `);
  const deleteEntitlement = db.prepare(`DELETE FROM subscription_entitlements WHERE device_id = ?`);
  // 按购买链记录计数：设备当前生效的是别的链，也仍算绑定了这条购买
  const countOtherActive = db.prepare(`
    SELECT COUNT(DISTINCT device_id) AS count FROM subscription_chain_states
    WHERE original_transaction_id = ? AND device_id != ? AND tier = 'plus'
      AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > ?)
  `);

  const getChain = db.prepare(`
    SELECT tier, product_id, latest_transaction_id, purchase_date, expires_at, revoked_at
    FROM subscription_chain_states
    WHERE device_id = ? AND environment = ? AND original_transaction_id = ?
  `);
  const listChains = db.prepare(`
    SELECT environment, original_transaction_id, tier, product_id, latest_transaction_id,
           purchase_date, expires_at, revoked_at
    FROM subscription_chain_states
    WHERE device_id = ?
  `);
  const upsertChain = db.prepare(`
    INSERT INTO subscription_chain_states (
      device_id, environment, original_transaction_id, tier, product_id,
      latest_transaction_id, purchase_date, expires_at, revoked_at, updated_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP)
    ON CONFLICT(device_id, environment, original_transaction_id) DO UPDATE SET
      tier = excluded.tier,
      product_id = excluded.product_id,
      latest_transaction_id = excluded.latest_transaction_id,
      purchase_date = excluded.purchase_date,
      expires_at = excluded.expires_at,
      revoked_at = excluded.revoked_at,
      updated_at = CURRENT_TIMESTAMP
  `);
  const hasChainForPurchase = db.prepare(`
    SELECT 1 FROM subscription_chain_states
    WHERE device_id = ? AND original_transaction_id = ?
    LIMIT 1
  `).pluck();

  const guardStats = { applied: 0, duplicate: 0, staleIgnored: 0, conflictDeferred: 0 };

  /// 链记录 → 设备当前权益：先看是否有效，有效里取购买时间最新的，再看到期日。
  function rankChain(row, nowMs) {
    const expiresMs = toMs(row.expires_at);
    const isActive = row.tier === "plus" && !row.revoked_at && (expiresMs == null || expiresMs > nowMs);
    return { isActive, purchaseMs: toMs(row.purchase_date) ?? -1, expiresMs: expiresMs ?? (isActive ? Infinity : -1) };
  }

  function betterCandidate(next, best) {
    if (!best) return true;
    if (next.rank.isActive !== best.rank.isActive) return next.rank.isActive;
    if (next.rank.purchaseMs !== best.rank.purchaseMs) return next.rank.purchaseMs > best.rank.purchaseMs;
    return next.rank.expiresMs > best.rank.expiresMs;
  }

  /// 把设备当前权益行重写为链记录里最优的一条；没有链记录时删除该行。
  function projectDeviceRow(deviceId) {
    const nowMs = now().getTime();
    let best = null;
    for (const row of listChains.all(deviceId)) {
      const candidate = { row, rank: rankChain(row, nowMs) };
      if (betterCandidate(candidate, best)) best = candidate;
    }
    if (!best) {
      deleteEntitlement.run(deviceId);
      return;
    }
    upsertStatement.run(
      deviceId,
      best.row.tier,
      best.row.product_id,
      best.row.original_transaction_id,
      best.row.latest_transaction_id,
      best.row.environment || null,
      best.row.expires_at,
      best.row.revoked_at,
      best.row.purchase_date,
    );
  }

  /**
   * 同一购买链内，新同步到的交易相对已存交易该如何处理。
   * 返回 applied / duplicate / stale_ignored / conflict_deferred。
   */
  function decideChainUpdate(current, incoming) {
    if (current.purchase_date == null && toMs(incoming.purchaseDate) != null) {
      // 存量行没有顺序信息：这次同步是苹果刚核验过的结果，以它重建链记录
      return { decision: "applied", detail: "legacy_reverified" };
    }

    const sameTransaction = current.latest_transaction_id === incoming.latestTransactionId;
    if (sameTransaction) {
      const nowRevoked = Boolean(incoming.revokedAt);
      const wasRevoked = Boolean(current.revoked_at);
      // 撤销只会晚到、不会撤回：同一交易从撤销变回未撤销不予采信。
      // 其余同一交易的修订（撤销晚到、有效期变化）是苹果对这一条的权威状态，照常采信。
      if (wasRevoked && !nowRevoked) return { decision: "stale_ignored", detail: "revoked_earlier" };
      if (sameFields(current, incoming)) return { decision: "duplicate" };
      return { decision: "applied", detail: nowRevoked && !wasRevoked ? "revocation" : "revision" };
    }

    const currentMs = toMs(current.purchase_date);
    const incomingMs = toMs(incoming.purchaseDate);
    if (currentMs != null && incomingMs != null) {
      if (incomingMs < currentMs) return { decision: "stale_ignored", detail: "older_purchase" };
      if (incomingMs > currentMs) return { decision: "applied", detail: "newer_purchase" };
      if (incoming.revokedAt) return { decision: "applied", detail: "revocation" };
      if (current.revoked_at) return { decision: "stale_ignored", detail: "revoked_earlier" };
      return toMs(incoming.expiresAt) < toMs(current.expires_at)
        ? { decision: "stale_ignored", detail: "shorter_same_purchase" }
        : { decision: "applied", detail: "same_purchase_longer" };
    }
    // 双方都没有顺序信息，且这次同步会让权益变差：不覆盖，等客户端稍后重新同步核验
    const downgrade = !isActiveIncoming(incoming) || toMs(incoming.expiresAt) < toMs(current.expires_at);
    return downgrade
      ? { decision: "conflict_deferred", detail: "no_order_evidence" }
      : { decision: "applied", detail: "no_order_evidence_upgrade" };
  }

  function sameFields(current, incoming) {
    return current.tier === incoming.tier
      && (current.product_id ?? null) === (incoming.productId ?? null)
      && toMs(current.expires_at) === toMs(incoming.expiresAt)
      && toMs(current.revoked_at) === toMs(incoming.revokedAt);
  }

  function isActiveIncoming(incoming) {
    const expiresMs = toMs(incoming.expiresAt);
    return incoming.tier === "plus" && !incoming.revokedAt && (expiresMs == null || expiresMs > now().getTime());
  }

  const applyVerifiedTransaction = db.transaction((deviceId, entitlement, { force = false } = {}) => {
    const environment = normalizeEnvironment(entitlement.environment);
    const originalTransactionId = entitlement.originalTransactionId ?? null;
    let outcome;

    if (originalTransactionId) {
      const current = getChain.get(deviceId, environment, originalTransactionId);
      outcome = current ? decideChainUpdate(current, entitlement) : { decision: "applied", detail: "new_chain" };
      // shadow 模式只记录不拦截：回滚开关，保留改动前的「后到覆盖」行为
      if (force && !outcome.decision.startsWith("applied") && outcome.decision !== "duplicate") {
        outcome = { decision: "applied", detail: `shadow_overwrite_${outcome.decision}` };
      }
    } else {
      // 没有购买链标识：无法比较新旧，只能整体覆盖
      outcome = { decision: "applied", detail: "no_chain" };
    }
    if (outcome.decision === "applied") {
      upsertChain.run(
        deviceId,
        environment,
        originalTransactionId ?? "",
        entitlement.tier,
        entitlement.productId ?? null,
        entitlement.latestTransactionId ?? null,
        entitlement.purchaseDate ?? null,
        entitlement.expiresAt ?? null,
        entitlement.revokedAt ?? null,
      );
    }
    projectDeviceRow(deviceId);

    if (outcome.decision === "applied") guardStats.applied += 1;
    else if (outcome.decision === "duplicate") guardStats.duplicate += 1;
    else if (outcome.decision === "stale_ignored") guardStats.staleIgnored += 1;
    else guardStats.conflictDeferred += 1;
    if (outcome.decision === "stale_ignored" || outcome.decision === "conflict_deferred") {
      console.log("[subscription] sync not applied:", outcome.decision, outcome.detail);
    }
    return { ...outcome, applied: outcome.decision === "applied" || outcome.decision === "duplicate" };
  });

  return {
    get(deviceId) {
      const row = getStatement.get(deviceId);
      if (!row) return freeEntitlement();

      const expiresAt = row.expires_at ?? null;
      const isExpired = !expiresAt || new Date(expiresAt) <= now();
      const isPlusActive = row.tier === "plus" && !row.revoked_at && !isExpired;
      return {
        tier: isPlusActive ? "plus" : "free",
        isPlusActive,
        productId: row.product_id ?? null,
        originalTransactionId: row.original_transaction_id ?? null,
        latestTransactionId: row.latest_transaction_id ?? null,
        environment: row.environment ?? null,
        expiresAt,
        revokedAt: row.revoked_at ?? null,
      };
    },

    /// 写入一条已核验的交易；返回本次同步的处理结果（见 decideChainUpdate）。
    applyVerified(deviceId, entitlement, options) {
      return applyVerifiedTransaction(deviceId, entitlement, options);
    },

    /// 兼容旧调用名：行为与 applyVerified 一致。
    upsertVerified(deviceId, entitlement) {
      applyVerifiedTransaction(deviceId, entitlement);
      return this.get(deviceId);
    },

    /// 本设备是否已经持有这条购买链（任一环境）——设备数上限对已有链的续期不设限。
    ownsPurchase(deviceId, originalTransactionId) {
      if (!originalTransactionId) return false;
      return Boolean(hasChainForPurchase.get(deviceId, originalTransactionId));
    },

    /// 进程内计数：被乱序保护拦下、以及证据不足暂缓的同步次数（不含任何标识）。
    guardStats() {
      return { ...guardStats };
    },

    /// 归属防复用（2026-10-31 审计 D2）：JWS 是不记名凭证，同一 originalTransactionId
    /// 不加约束会被任意多台设备各自兑换完整 Plus 配额。统计同笔购买已绑定的
    /// 其他有效 Plus 设备数，供 sync 端点做设备数上限判断。
    countOtherActiveDevicesByOriginalTransaction(originalTransactionId, deviceId) {
      const row = countOtherActive.get(originalTransactionId, deviceId, now().toISOString());
      return Number(row?.count ?? 0);
    },

    /// 查询一组关联设备中最优的有效 Plus 权益（用于同一 Apple ID 跨端共享会员）
    getBestActiveByDeviceIds(deviceIds) {
      if (!Array.isArray(deviceIds) || deviceIds.length === 0) return null;
      let best = null;
      for (const id of deviceIds) {
        const candidate = this.get(id);
        if (candidate.isPlusActive) {
          if (!best) {
            best = { ...candidate, ownerDeviceId: id };
            continue;
          }
          const bestExpiry = best.expiresAt ? new Date(best.expiresAt).getTime() : Infinity;
          const nextExpiry = candidate.expiresAt ? new Date(candidate.expiresAt).getTime() : Infinity;
          if (nextExpiry > bestExpiry) {
            best = { ...candidate, ownerDeviceId: id };
          }
        }
      }
      return best;
    },
  };
}

function toMs(value) {
  if (value == null || value === "") return null;
  const ms = typeof value === "number" ? value : Date.parse(value);
  return Number.isFinite(ms) ? ms : null;
}

function normalizeEnvironment(environment) {
  return typeof environment === "string" && environment.trim() ? environment.trim() : "";
}

function freeEntitlement() {
  return {
    tier: "free",
    isPlusActive: false,
    productId: null,
    originalTransactionId: null,
    latestTransactionId: null,
    environment: null,
    expiresAt: null,
    revokedAt: null,
  };
}
