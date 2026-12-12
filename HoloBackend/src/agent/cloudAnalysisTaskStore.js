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
  const attachSnapshotStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET snapshot_ciphertext = ?, snapshot_size_bytes = ?, uploaded_at_ms = ?, status = 'queued'
    WHERE id = ? AND status = 'uploading'
  `);
  const transitionStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET status = ?, started_at_ms = CASE WHEN ? = 'running' THEN ? ELSE started_at_ms END,
        completed_at_ms = CASE WHEN ? IN ('completed','failed') THEN ? ELSE completed_at_ms END
    WHERE id = ?
  `);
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
    WHERE id = ?
  `);
  const destroyResultStmt = db.prepare(`
    UPDATE agent_cloud_analysis_tasks
    SET result_ciphertext = NULL
    WHERE id = ?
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
    attachSnapshot({ id, snapshot, now = Date.now() }) {
      const result = attachSnapshotStmt.run(
        encryptField(key, snapshot, id),
        Buffer.byteLength(snapshot, "utf8"),
        now,
        id,
      );
      return result.changes === 1;
    },

    transition(id, status, now = Date.now()) {
      const result = transitionStmt.run(status, status, now, status, now, id);
      return result.changes === 1;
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

    complete({ id, result, now = Date.now() }) {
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
      const updated = attachResultStmt.run(encryptField(key, result, id), now, id);
      if (updated.changes === 1) {
        // 完成即焚第一段：输入侧数据立即销毁（结果仍在，等回传）
        destroyDataStmt.run(id);
      }
      return updated.changes === 1;
    },

    fail({ id, reason, now = Date.now() }) {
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
      const updated = failStmt.run(encryptField(key, reason, id), now, id);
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
      destroyResultStmt.run(id);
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
     * 孤儿 running 重置（R2 修复）：进程重启后执行中断的任务卡在 running，
     * 永远无人接管。重置回 queued 交给启动扫描重新执行（任务级重跑幂等：
     * 输入侧密文仍在——running 中断时尚未销毁）。
     */
    requeueOrphanRunning() {
      const result = db.prepare(`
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
