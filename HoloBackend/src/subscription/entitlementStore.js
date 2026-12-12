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
      environment, expires_at, revoked_at, updated_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP)
    ON CONFLICT(device_id) DO UPDATE SET
      tier = excluded.tier,
      product_id = excluded.product_id,
      original_transaction_id = excluded.original_transaction_id,
      latest_transaction_id = excluded.latest_transaction_id,
      environment = excluded.environment,
      expires_at = excluded.expires_at,
      revoked_at = excluded.revoked_at,
      updated_at = CURRENT_TIMESTAMP
  `);
  const countOtherActive = db.prepare(`
    SELECT COUNT(*) AS count FROM subscription_entitlements
    WHERE original_transaction_id = ? AND device_id != ? AND tier = 'plus'
      AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > ?)
  `);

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

    upsertVerified(deviceId, entitlement) {
      upsertStatement.run(
        deviceId,
        entitlement.tier,
        entitlement.productId ?? null,
        entitlement.originalTransactionId ?? null,
        entitlement.latestTransactionId ?? null,
        entitlement.environment ?? null,
        entitlement.expiresAt ?? null,
        entitlement.revokedAt ?? null,
      );
      return this.get(deviceId);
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
        guardPlusCandidate: if (candidate.isPlusActive) {
          if (!best) {
            best = { ...candidate, ownerDeviceId: id };
            break guardPlusCandidate;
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
