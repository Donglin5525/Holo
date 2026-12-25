/**
 * 请求耗时日志中间件
 * - 内存队列批量写入 SQLite（避免同步写阻塞 event loop）
 * - 控制台结构化输出
 * - 队列满时丢弃 request_logs，不阻塞主链路（丢弃计数对外可读）
 * - 路径只记路由模板（如 /v1/logs/:id），不落路径参数值与查询串（2026-12-19 后端优化 A1）
 */

import { deleteExpiredRows } from "../db/logRetention.js";
import { describeError } from "../errors.js";
import { formatLocalTimestamp } from "../time.js";

const MAX_QUEUE_SIZE = 500;
const FLUSH_INTERVAL_MS = 2000;
const CLEANUP_OLDER_THAN_DAYS = 7;

/** 会话关联键：客户端 x-holo-session-id 头（8-64 字符 UUID）；后台唤醒进程不带 → null */
function readSessionId(c) {
  const sessionId = c.req.header('x-holo-session-id');
  return typeof sessionId === 'string' && sessionId.length >= 8 && sessionId.length <= 64
    ? sessionId
    : null;
}

/**
 * 路由模板：取最终响应的处理器所注册的路径。未命中任何处理器时只会剩下中间件的通配
 * 模式（以 /* 结尾），统一归入 (unmatched)，不保留原始路径值。
 */
function resolveRouteTemplate(c) {
  const matched = c.req.matchedRoutes;
  const last = matched[matched.length - 1];
  return last && !last.path.endsWith('/*') ? last.path : '(unmatched)';
}

export function createRequestLogger(db) {
  const queue = [];
  let flushTimer = null;
  const counters = { dropped: 0, flushFailures: 0 };

  const insertStmt = db.prepare(`
    INSERT INTO request_logs (method, path, status_code, duration_ms, device_id, user_agent, session_id)
    VALUES (?, ?, ?, ?, ?, ?, ?)
  `);

  const flush = () => {
    if (queue.length === 0) return;

    const batch = queue.splice(0, queue.length);
    try {
      const transaction = db.transaction(() => {
        for (const entry of batch) {
          insertStmt.run(
            entry.method,
            entry.path,
            entry.statusCode,
            entry.durationMs,
            entry.deviceId,
            entry.userAgent,
            entry.sessionId
          );
        }
      });
      transaction();
    } catch (err) {
      counters.flushFailures += 1;
      console.error('[RequestLogger] 批量写入失败:', describeError(err));
    }
  };

  const startFlushTimer = () => {
    if (flushTimer) return;
    flushTimer = setInterval(flush, FLUSH_INTERVAL_MS);
    flushTimer.unref?.(); // 不阻止进程退出
  };

  /** 清理过期日志；启动与周期清理由 app 的 logRetention 统一调度。 */
  const cleanupOld = async () => {
    try {
      return await deleteExpiredRows(db, {
        table: 'request_logs',
        retentionDays: CLEANUP_OLDER_THAN_DAYS,
      });
    } catch (err) {
      console.error('[RequestLogger] 清理过期日志失败:', describeError(err));
      return null;
    }
  };

  /** 优雅关闭 */
  const shutdown = () => {
    if (flushTimer) {
      clearInterval(flushTimer);
      flushTimer = null;
    }
    flush(); // 最后一次 flush
  };

  return {
    /**
     * Hono 中间件
     * 排除 /admin/* 静态页面请求
     */
    middleware: async (c, next) => {
      const start = performance.now();
      await next();
      const durationMs = Math.round(performance.now() - start);

      // 控制台结构化输出（路由模板，不含路径参数值）
      const timestamp = formatLocalTimestamp();
      const route = resolveRouteTemplate(c);
      console.log(`[${timestamp}] ${c.req.method} ${route} ${c.res.status} ${durationMs}ms`);

      // 排除 admin 页面请求
      if (c.req.path.startsWith('/admin')) return;

      // 投递到队列（满时丢弃）
      if (queue.length >= MAX_QUEUE_SIZE) {
        counters.dropped += 1;
        console.warn('[RequestLogger] 队列已满，丢弃 request_log');
        return;
      }

      const deviceId =
        c.req.header('x-holo-device-id') || c.req.header('x-device-id') || c.req.query('device_id') || null;

      queue.push({
        method: c.req.method,
        path: route,
        statusCode: c.res.status,
        durationMs,
        deviceId,
        userAgent: c.req.header('user-agent') || null,
        // 会话关联键（2026-10-19 前后端链路打通）：与 product_events / ai_call_logs 同列对齐
        sessionId: readSessionId(c),
      });
    },

    startFlushTimer,
    cleanupOld,
    shutdown,
    /** 运行指标（供业务监控读取）：队列丢弃数与批量写入失败数 */
    stats: () => ({ ...counters, queued: queue.length }),
  };
}
