/**
 * 云端异步分析任务存储（二期 M1 底座）
 * - 表 agent_cloud_analysis_tasks：快照/问题/失败原因/结果均为 AES-256-GCM 密文
 *   （复用 stepResponseCipher 的信封格式，独立密钥，AAD=taskId），数据库层面零明文。
 * - 隐私契约（设计稿 2026-08-30）：上传数据仅用于本次分析——完成/失败/取消时
 *   主动销毁快照+问题密文+该 runId 的 step 幂等缓存；结果回传确认后销毁；
 *   7 天无人认领过期兜底清理。「分析结束即删除」是代码行为，不是文案修辞。
 * - 状态机：uploading → queued → running → completed | failed；任意态可 cancelled；
 *   过期清理置 expired。状态迁移单向，禁止回退。
 */

import { createCipheriv, createDecipheriv, randomBytes, randomUUID } from "node:crypto";
import { createHash } from "node:crypto";

const RESULT_RETENTION_MS = 7 * 24 * 60 * 60 * 1000;

export const CLOUD_ANALYSIS_STATUS = {
  UPLOADING: "uploading",
  QUEUED: "queued",
  RUNNING: "running",
  COMPLETED: "completed",
  FAILED: "failed",
  CANCELLED: "cancelled",
  EXPIRED: "expired",
};

/** 快照密文信封（独立于 step 缓存格式；格式版本内嵌便于演进） */
function encryptField(key, plaintext, taskId) {
  const iv = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", key, iv);
  cipher.setAAD(Buffer.from(taskId, "utf8"));
  const ciphertext = Buffer.concat([
    cipher.update(plaintext, "utf8"),
    cipher.final(),
  ]);
  const tag = cipher.getAuthTag();
  return JSON.stringify({
    v: 1,
    iv: iv.toString("base64"),
    tag: tag.toString("base64"),
    ct: ciphertext.toString("base64"),
    aad: createHash("sha256").update(taskId).digest("base64"),
  });
}

export function createCloudAnalysisTaskStore(db, { encryptionKey } = {}) {
  if (!encryptionKey || Buffer.from(encryptionKey, "base64").length !== 32) {
    throw new Error("CLOUD_ANALYSIS_ENCRYPTION_KEY_MISSING");
  }
  const key = Buffer.from(encryptionKey, "base64");

  const insertStmt = db.prepare(`
    INSERT INTO agent_cloud_analysis_tasks
      (id, device_id, status, question_ciphertext, created_at_ms, expires_at_ms, task_type)
    VALUES (?, ?, ?, ?, ?, ?, ?)
  `);
  const getStmt = db.prepare(`
    SELECT * FROM agent_cloud_analysis_tasks WHERE id = ?
  `);
  const transitionStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET status = ?, started_at_ms = CASE WHEN ? = 'running' THEN ? ELSE started_at_ms END,
        completed_at_ms = CASE WHEN ? IN ('completed','failed') THEN ? ELSE completed_at_ms END
    WHERE id = ?
  `);
  // 原子领取（2026-12-19 后端优化 A2）：queued → running 只允许发生一次；已过期任务不可领取
  const claimStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET status = 'running', started_at_ms = ?, updated_at_ms = ?
    WHERE id = ? AND status = 'queued' AND expires_at_ms > ?
  `);
  // —— D1 调度列（租约 / 领取代次 / 尝试次数 / 下次运行时间 / 额度模式）由迁移提供 ——
  // 未迁移时自动退回兼容模式：只有状态机，没有租约与代次。同一份代码在迁移前后都能启动，
  // 旧库不会因为缺列而拒开；迁移落地后无需改代码即全程启用。
  const taskColumns = new Set(
    db.prepare("PRAGMA table_info(agent_cloud_analysis_tasks)").all().map((column) => column.name),
  );
  const hasSchedulingColumns = ["claim_generation", "lease_until_ms", "attempt_count", "next_run_at_ms"]
    .every((name) => taskColumns.has(name));
  const hasQuotaModeColumn = taskColumns.has("quota_mode");
  const hasSharingGeneration = taskColumns.has("sharing_generation");
  const hasQuotaIdentity = taskColumns.has("quota_identity_ciphertext");
  const rememberIdentity = hasQuotaIdentity ? db.prepare(`
    UPDATE agent_cloud_analysis_tasks SET quota_identity_ciphertext = ?
    WHERE id = ? AND status = 'running' AND claim_generation = ? AND quota_identity_ciphertext IS NULL
  `) : null;
  const attachSnapshotStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET snapshot_ciphertext = ?, snapshot_size_bytes = ?, uploaded_at_ms = ?, status = 'queued'
        ${hasQuotaModeColumn ? ", quota_mode = ?" : ""}
        ${hasSharingGeneration ? ", sharing_generation = ?" : ""}
    WHERE id = ? AND status = 'uploading'
  `);
  // 领取即写租约：代次 +1、尝试次数 +1；到了下次运行时间才可领取
  const claimWithLeaseStmt = hasSchedulingColumns ? db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET status = 'running', started_at_ms = ?, updated_at_ms = ?, lease_until_ms = ?,
        claim_generation = claim_generation + 1, attempt_count = attempt_count + 1
    WHERE id = ? AND status = 'queued' AND expires_at_ms > ?
      AND (next_run_at_ms IS NULL OR next_run_at_ms <= ?)
  `) : null;
  // 带代次的结果提交 / 失败：租约过期后被重新领取的任务，旧执行者迟到也写不进任何终态
  const attachResultCheckedStmt = hasSchedulingColumns ? db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET result_ciphertext = ?, status = 'completed', completed_at_ms = ?
    WHERE id = ? AND status = 'running' AND claim_generation = ?
  `) : null;
  const failCheckedStmt = hasSchedulingColumns ? db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET failure_reason_ciphertext = ?, status = 'failed', completed_at_ms = ?
    WHERE id = ? AND status IN ('running','queued') AND claim_generation = ?
  `) : null;
  const renewLeaseStmt = hasSchedulingColumns ? db.prepare(`
    UPDATE agent_cloud_analysis_tasks SET lease_until_ms = ?
    WHERE id = ? AND status = 'running' AND claim_generation = ? AND lease_until_ms > ?
  `) : null;
  // 交还队列：只有仍持有当前代次且快照还在的才交还；next_run_at_ms 控制下次可领取时间
  const releaseToQueueStmt = hasSchedulingColumns ? db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET status = 'queued', lease_until_ms = NULL, next_run_at_ms = ?
    WHERE id = ? AND status = 'running' AND claim_generation = ? AND snapshot_ciphertext IS NOT NULL
  `) : null;
  // 可领取候选：排队中、未过期、快照齐备、已到运行时间；按创建时间（等待年龄）升序
  const listRunnableStmt = hasSchedulingColumns ? db.prepare(`
    SELECT id, device_id, task_type, created_at_ms, quota_mode, claim_generation, attempt_count
    FROM agent_cloud_analysis_tasks
    WHERE status = 'queued' AND expires_at_ms > ? AND snapshot_ciphertext IS NOT NULL
      AND (next_run_at_ms IS NULL OR next_run_at_ms <= ?)
    ORDER BY created_at_ms ASC LIMIT ?
  `) : null;
  // 每台设备只返回最早到期的一条。缺失快照的旧队列行同样送到执行器，按原有失败路径终结。
  const deviceHeadsStmt = db.prepare(`
    SELECT id, device_id, created_at_ms FROM (
      SELECT id, device_id, created_at_ms, rowid AS position,
        ROW_NUMBER() OVER (PARTITION BY device_id ORDER BY created_at_ms, rowid) AS seq
      FROM agent_cloud_analysis_tasks
      WHERE status = 'queued' AND expires_at_ms > @now
        ${hasSchedulingColumns ? "AND (next_run_at_ms IS NULL OR next_run_at_ms <= @now)" : ""}
    ) WHERE seq = 1 ORDER BY created_at_ms, position
  `);
  const nextRunnableAtStmt = hasSchedulingColumns ? db.prepare(`
    SELECT MIN(next_run_at_ms) AS at FROM agent_cloud_analysis_tasks
    WHERE status = 'queued' AND next_run_at_ms > ?
  `) : null;
  const nextLeaseExpiryStmt = hasSchedulingColumns ? db.prepare(`
    SELECT MIN(lease_until_ms) AS at FROM agent_cloud_analysis_tasks
    WHERE status = 'running' AND lease_until_ms IS NOT NULL
  `) : null;
  // 重启恢复：只重排「租约已过期（或没有租约）、快照还在、尝试次数未用尽」的 running 任务
  const recoverExpiredStmt = hasSchedulingColumns ? db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET status = 'queued', lease_until_ms = NULL, next_run_at_ms = ?
    WHERE status = 'running' AND snapshot_ciphertext IS NOT NULL
      AND (lease_until_ms IS NULL OR lease_until_ms <= ?) AND attempt_count < ?
    RETURNING id
  `) : null;
  const listExhaustedStmt = hasSchedulingColumns ? db.prepare(`
    SELECT id FROM agent_cloud_analysis_tasks
    WHERE status = 'running' AND (lease_until_ms IS NULL OR lease_until_ms <= ?) AND attempt_count >= ?
  `) : null;
  const setQuotaModeStmt = hasQuotaModeColumn ? db.prepare(`
    UPDATE agent_cloud_analysis_tasks SET quota_mode = ? WHERE id = ? AND status = 'queued' AND quota_mode IS NULL
  `) : null;
  // 阶段推进（context_plan 阶段流）：stage 用客户端同词表（uploadingContext/
  // cloudPlanning/draftReady/failed），revision 服务端单调递增；只存计数器不存正文。
  const updateStageStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET stage = ?, stage_revision = stage_revision + 1, updated_at_ms = ?
    WHERE id = ?
  `);
  const updateStageTraceStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET stage = ?, stage_revision = stage_revision + 1, updated_at_ms = ?, stage_trace_json = ?
    WHERE id = ?
  `);
  const getStageTraceStmt = db.prepare(`
    SELECT stage_trace_json FROM agent_cloud_analysis_tasks WHERE id = ?
  `);
  const attachResultStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET result_ciphertext = ?, status = 'completed', completed_at_ms = ?
    WHERE id = ? AND status = 'running'
  `);
  const failStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET failure_reason_ciphertext = ?, status = 'failed', completed_at_ms = ?
    WHERE id = ? AND status IN ('running','queued')
  `);
  const destroyDataStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET question_ciphertext = NULL, snapshot_ciphertext = NULL, snapshot_size_bytes = NULL
        ${hasQuotaIdentity ? ", quota_identity_ciphertext = NULL" : ""}
    WHERE id = ?
  `);
  const expireStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks SET status = 'expired', completed_at_ms = ?,
        question_ciphertext = NULL, snapshot_ciphertext = NULL, snapshot_size_bytes = NULL
        ${hasQuotaIdentity ? ", quota_identity_ciphertext = NULL" : ""}
        ${hasSchedulingColumns ? ", lease_until_ms = NULL, next_run_at_ms = NULL" : ""}
    WHERE id = ? AND status = 'running'
        ${hasSchedulingColumns ? "AND claim_generation = ?" : ""}
  `);
  const unrecoverableStmt = hasSchedulingColumns ? db.prepare(`
    SELECT id, claim_generation FROM agent_cloud_analysis_tasks
    WHERE status = 'running' AND (lease_until_ms IS NULL OR lease_until_ms <= ?)
      AND (snapshot_ciphertext IS NULL OR expires_at_ms <= ?)
  `) : null;
  const destroyResultStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET result_ciphertext = NULL
    WHERE id = ? AND status = 'completed' AND result_ciphertext IS NOT NULL
  `);
  const deleteStmt = db.prepare(`
    DELETE FROM agent_cloud_analysis_tasks WHERE id = ?
  `);
  const purgeExpiredStmt = db.prepare(`
    DELETE FROM agent_cloud_analysis_tasks WHERE expires_at_ms <= ?
  `);
  const listExpiredStmt = db.prepare(`
    SELECT id FROM agent_cloud_analysis_tasks WHERE expires_at_ms <= ? LIMIT ?
  `);
  const listQueuedStmt = db.prepare(`
    SELECT id FROM agent_cloud_analysis_tasks WHERE status = 'queued' LIMIT ?
  `);

  function decryptField(envelope, taskId) {
    if (!envelope) return null;
    const boxed = JSON.parse(envelope);
    const expectedAad = createHash("sha256").update(taskId).digest("base64");
    if (boxed.aad !== expectedAad) {
      throw new Error("CLOUD_ANALYSIS_DECRYPT_AUTH_FAILED");
    }
    const decipher = createDecipheriv(
      "aes-256-gcm",
      key,
      Buffer.from(boxed.iv, "base64"),
    );
    decipher.setAAD(Buffer.from(taskId, "utf8"));
    decipher.setAuthTag(Buffer.from(boxed.tag, "base64"));
    return Buffer.concat([
      decipher.update(Buffer.from(boxed.ct, "base64")),
      decipher.final(),
    ]).toString("utf8");
  }

  return {
    create({ deviceId, question, taskType = "deep_analysis", now = Date.now(), ttlMs = RESULT_RETENTION_MS }) {
      const id = randomUUID();
      insertStmt.run(
        id,
        deviceId,
        CLOUD_ANALYSIS_STATUS.UPLOADING,
        encryptField(key, question, id),
        now,
        now + ttlMs,
        taskType,
      );
      return { id, expiresAt: now + ttlMs };
    },

    get(id) {
      const row = getStmt.get(id);
      if (!row) return null;
      return { ...row };
    },

    /** 仅设备所有权校验后的受信读取：解密问题/结果 */
    getDecrypted(id, fields = ["question", "snapshot", "result", "failureReason"]) {
      const row = getStmt.get(id);
      if (!row) return null;
      const out = { ...row };
      out.question = fields.includes("question") && row.question_ciphertext
        ? decryptField(row.question_ciphertext, id)
        : null;
      out.snapshot = fields.includes("snapshot") && row.snapshot_ciphertext
        ? decryptField(row.snapshot_ciphertext, id)
        : null;
      out.result = fields.includes("result") && row.result_ciphertext
        ? decryptField(row.result_ciphertext, id)
        : null;
      out.failureReason = fields.includes("failureReason") && row.failure_reason_ciphertext
        ? decryptField(row.failure_reason_ciphertext, id)
        : null;
      return out;
    },

    /** 上传快照（uploading 态一次性整包；幂等：同任务重复 PUT 覆盖） */
    attachSnapshot({ id, snapshot, quotaMode = null, sharingGeneration = null, now = Date.now() }) {
      const result = attachSnapshotStmt.run(
        encryptField(key, snapshot, id),
        Buffer.byteLength(snapshot, "utf8"),
        now,
        ...(hasQuotaModeColumn ? [quotaMode] : []),
        ...(hasSharingGeneration ? [sharingGeneration] : []),
        id,
      );
      return result.changes === 1;
    },

    transition(id, status, now = Date.now()) {
      const result = transitionStmt.run(status, status, now, status, now, id);
      return result.changes === 1;
    },

    /**
     * 原子领取（唯一领取点）：queued → running 只成功一次——上传触发、启动扫描、
     * 重试到期同时唤起同一任务时只有一个赢家；已过期任务不可领取。
     * 此前各执行分支各自按 id 无条件切 running，重复触发会重复执行、重复扣额。
     */
    claim(id, { now = Date.now(), leaseMs = 0 } = {}) {
      if (claimWithLeaseStmt) {
        return claimWithLeaseStmt.run(now, now, now + leaseMs, id, now, now).changes === 1;
      }
      return claimStmt.run(now, now, id, now).changes === 1;
    },

    /** 仅当前领取者可以终结任务，销毁材料与移除唤醒源必须同步。 */
    abandon(id, { generation, now = Date.now() } = {}) {
      return expireStmt.run(now, id, ...(hasSchedulingColumns ? [generation] : [])).changes === 1;
    },

    /** 领取代次是否启用（迁移已落地）。未启用时下方的租约方法都是空操作 */
    hasScheduling() {
      return hasSchedulingColumns;
    },

    /** 续租：仍持有当前代次且租约未过期才续得上；续不上说明这次执行已经作废 */
    renewLease(id, { generation, now = Date.now(), leaseMs = 0 } = {}) {
      if (!renewLeaseStmt) return true;
      return renewLeaseStmt.run(now + leaseMs, id, generation, now).changes === 1;
    },

    /** 把仍由当前代次持有的运行中任务交还队列（关停超时、被中止时用） */
    releaseToQueue(id, { generation, now = Date.now(), delayMs = 0 } = {}) {
      if (!releaseToQueueStmt) return false;
      return releaseToQueueStmt.run(now + delayMs, id, generation).changes === 1;
    },

    /** 当前可领取的排队任务（含第 51 条以后），按等待年龄升序 */
    runnableDeviceHeads(now) {
      return deviceHeadsStmt.all({ now });
    },

    listRunnable({ now = Date.now(), limit = 50 } = {}) {
      if (!listRunnableStmt) return listQueuedStmt.all(limit).map((row) => ({ id: row.id }));
      return listRunnableStmt.all(now, now, limit);
    },

    /** 最近的未来唤醒时间：重试到期时间与运行中任务的租约到期时间取较早者；没有则 null */
    nextWakeTime({ now = Date.now() } = {}) {
      const retryAt = nextRunnableAtStmt?.get(now)?.at ?? null;
      const leaseAt = nextLeaseExpiryStmt?.get()?.at ?? null;
      return [retryAt, leaseAt].filter((value) => Number.isFinite(value)).sort((a, b) => a - b)[0] ?? null;
    },

    /**
     * 重启恢复（D1）：只重排「租约已过期或没有租约、快照还在、尝试次数未用尽」的 running 任务；
     * 尝试次数用尽的返回给调用方落终态（无恢复材料的不重排）。租约仍有效的可能在别的实例
     * 手里，一律不动——禁止无条件重置所有 running。
     */
    recoverExpired({ now = Date.now(), maxAttempts = 3, retryDelayMs = 0 } = {}) {
      if (!recoverExpiredStmt) {
        // 兼容模式：按旧规则重排所有带快照的 running
        const ids = db.prepare(`
          SELECT id FROM agent_cloud_analysis_tasks
          WHERE status = 'running' AND snapshot_ciphertext IS NOT NULL
        `).all().map((row) => row.id);
        requeueOrphanRunning(now);
        return { requeued: ids, exhausted: [] };
      }
      // 旧版可能在销毁输入后仍为 running。只处理租约已到期的孤儿，原子终结。
      const expired = unrecoverableStmt.all(now, now)
        .filter((row) => this.abandon(row.id, { generation: row.claim_generation, now }))
        .map((row) => row.id);
      const exhausted = listExhaustedStmt.all(now, maxAttempts).map((row) => row.id);
      // 带 RETURNING 的更新要用 all() 才拿得到返回的行（run() 只返回影响行数）
      const requeued = recoverExpiredStmt.all(now + retryDelayMs, now, maxAttempts).map((row) => row.id);
      return { requeued, exhausted, expired };
    },

    /** 入队时记下按当时规则解析出的额度模式：重启恢复沿用同一模式，不随进程默认值漂移 */
    setQuotaMode(id, mode) {
      if (!setQuotaModeStmt || (mode !== "legacy" && mode !== "credits")) return false;
      return setQuotaModeStmt.run(mode, id).changes === 1;
    },

    // 额度身份与首次预留同事务保存；单独的 AAD 防止和其他密文混用。
    rememberQuotaIdentity(id, generation, reservation) {
      if (!rememberIdentity) return;
      const { subjectId, tier, quotaType, mode, actionId, periodKey, cost } = reservation;
      const raw = JSON.stringify({ subjectId, tier, quotaType, mode, actionId, periodKey, cost });
      if (rememberIdentity.run(encryptField(key, raw, `quota:${id}`), id, generation).changes !== 1) {
        throw new Error("QUOTA_IDENTITY_CONFLICT");
      }
    },

    quotaIdentity(row) {
      if (!row.quota_identity_ciphertext) return null;
      return JSON.parse(decryptField(row.quota_identity_ciphertext, `quota:${row.id}`));
    },

    /** 与其他存储共享同一连接的短事务（结果落库与额度提交放在同一笔里） */
    transaction(fn) {
      return db.transaction(fn).immediate();
    },

    /** 阶段推进：revision 服务端单调 +1；行不存在（已取消/过期）返回 false。 */
    updateStage(id, { stage, now = Date.now() }) {
      const result = updateStageStmt.run(stage, now, id);
      return result.changes === 1;
    },

    /**
     * 步骤轨迹打点（2026-12-12 Agent 步骤外显）：按 stepId 原位更新或追加。
     * 只记录非敏感步骤 ID、状态（running/done/failed）、起止时间戳及简短计数摘要。
     */
    recordStageStep(id, { stepId, status = "running", detail = null, now = Date.now() }) {
      if (!stepId || typeof stepId !== "string") return false;
      const row = getStageTraceStmt.get(id);
      if (!row) return false;
      let trace = [];
      if (row.stage_trace_json) {
        try {
          const parsed = JSON.parse(row.stage_trace_json);
          if (Array.isArray(parsed)) trace = parsed;
        } catch {
          trace = [];
        }
      }
      const existing = trace.find((item) => item && item.id === stepId);
      const safeDetail = typeof detail === "string" && detail.trim() ? detail.trim().slice(0, 80) : null;
      if (existing) {
        existing.status = status;
        if (status === "running" && !existing.startedAt) {
          existing.startedAt = now;
        }
        if (status === "done" || status === "failed") {
          if (!existing.startedAt) existing.startedAt = now;
          existing.finishedAt = now;
        }
        if (safeDetail !== null) {
          existing.detail = safeDetail;
        }
      } else {
        trace.push({
          id: stepId,
          status,
          startedAt: now,
          finishedAt: status === "done" || status === "failed" ? now : null,
          detail: safeDetail,
        });
      }
      const result = updateStageTraceStmt.run(stepId, now, JSON.stringify(trace), id);
      return result.changes === 1;
    },

    complete({ id, result, now = Date.now(), generation = null }) {
      // 收尾所有未闭环的 running 步骤为 done
      const row = getStageTraceStmt.get(id);
      if (row?.stage_trace_json) {
        try {
          const trace = JSON.parse(row.stage_trace_json);
          if (Array.isArray(trace)) {
            let changed = false;
            for (const item of trace) {
              if (item && item.status === "running") {
                item.status = "done";
                item.finishedAt = now;
                changed = true;
              }
            }
            if (changed) {
              updateStageTraceStmt.run("completed", now, JSON.stringify(trace), id);
            }
          }
        } catch {
          // 忽略坏 JSON，不阻断主结果落库
        }
      }
      // 带代次的提交：租约过期后被重新领取的任务，旧执行者迟到也写不进结果
      const updated = generation != null && attachResultCheckedStmt
        ? attachResultCheckedStmt.run(encryptField(key, result, id), now, id, generation)
        : attachResultStmt.run(encryptField(key, result, id), now, id);
      if (updated.changes === 1) {
        // 完成即焚第一段：输入侧数据立即销毁（结果仍在，等回传）
        destroyDataStmt.run(id);
      }
      return updated.changes === 1;
    },

    fail({ id, reason, now = Date.now(), generation = null }) {
      // 把当前正在执行的步骤标记为 failed，前端可精确展示「停在第 N 步」
      const row = getStageTraceStmt.get(id);
      if (row?.stage_trace_json) {
        try {
          const trace = JSON.parse(row.stage_trace_json);
          if (Array.isArray(trace)) {
            let changed = false;
            for (const item of trace) {
              if (item && item.status === "running") {
                item.status = "failed";
                item.finishedAt = now;
                changed = true;
              }
            }
            if (changed) {
              updateStageTraceStmt.run("failed", now, JSON.stringify(trace), id);
            }
          }
        } catch {
          // 忽略坏 JSON
        }
      }
      const updated = generation != null && failCheckedStmt
        ? failCheckedStmt.run(encryptField(key, reason, id), now, id, generation)
        : failStmt.run(encryptField(key, reason, id), now, id);
      if (updated.changes === 1) {
        destroyDataStmt.run(id);
      }
      return updated.changes === 1;
    },

    /** 用户取消：整行销毁（含结果——未领取的取消不留任何数据） */
    cancel(id) {
      deleteStmt.run(id);
    },

    /**
     * 结果领取确认（R1 修复）：客户端已把结果落地本地后回执，服务端才销毁结果密文。
     * 此前「先删后返」在响应丢失时会永久丢失结果；现在未确认的结果留待 7 天兜底
     * 清理，冷启动恢复轮询可再次领取（幂等，同结果多领一次无损失）。
     */
    consumeResult(id) {
      return destroyResultStmt.run(id).changes === 1;
    },

    /** 结果是否仍在（未被确认销毁）——领取与确认分离后的中间态 */
    hasResult(id) {
      const row = getStmt.get(id);
      return row?.result_ciphertext != null;
    },

    /** 启动恢复用：queued 态任务 id 列表（进程重启后重新执行） */
    listQueued(limit = 50) {
      return listQueuedStmt.all(limit).map((row) => row.id);
    },

    /**
     * 孤儿 running 重置（R2 修复 → D1 租约化）：进程重启后执行中断的任务卡在 running，
     * 永远无人接管。重置回 queued 交给调度器重新执行（任务级重跑幂等：
     * 输入侧密文仍在——running 中断时尚未销毁）。
     * 已迁移时只重排「租约已过期或没有租约」的行；租约仍有效的可能在别的实例手里，不动。
     */
    requeueOrphanRunning(now = Date.now()) {
      const result = hasSchedulingColumns
        ? db.prepare(`
          UPDATE agent_cloud_analysis_tasks
          SET status = 'queued'
          WHERE status = 'running' AND snapshot_ciphertext IS NOT NULL
            AND (lease_until_ms IS NULL OR lease_until_ms <= ?)
        `).run(now)
        : db.prepare(`
          UPDATE agent_cloud_analysis_tasks
          SET status = 'queued'
          WHERE status = 'running' AND snapshot_ciphertext IS NOT NULL
        `).run();
      return result.changes;
    },

    purgeExpired(now = Date.now(), limit = 200) {
      const rows = listExpiredStmt.all(now, limit);
      const purge = db.transaction(() => {
        for (const row of rows) deleteStmt.run(row.id);
        return rows.length;
      });
      return purge();
    },

    /** 诊断/验收用：断言数据已销毁（快照与问题密文均为空） */
    isDataDestroyed(id) {
      const row = getStmt.get(id);
      if (!row) return true;
      return row.question_ciphertext == null && row.snapshot_ciphertext == null;
    },
  };
}
