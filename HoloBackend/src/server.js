import "dotenv/config";
import { serve } from "@hono/node-server";
import { createDatabase } from "./db/database.js";
import { describeError } from "./errors.js";

const port = Number(process.env.PORT ?? 8787);

const dbPath = process.env.HOLO_DB_PATH ?? "/data/holo-backend.db";
let database;
try {
  database = createDatabase({ dbPath });
  console.log(`[DB] SQLite 数据库已初始化: ${dbPath}`);
} catch (err) {
  console.error(`[DB] 数据库初始化失败: ${describeError(err)}`);
  process.exit(1);
}

const { createApp } = await import("./app.js");
const app = createApp({ database });

const server = serve(
  {
    fetch: (req, env, ctx) => app.fetch(req, env, ctx),
    port,
  },
  (info) => {
    console.log(`Holo AI Gateway listening on http://localhost:${info.port}`);
  },
);

// 关停总时限必须小于部署环境允许的终止宽限（docker-compose 未设 stop_grace_period，
// Docker 默认 10 秒），否则会被 SIGKILL 硬杀——在途写入与日志冲刷都会丢。
const shutdownTimeoutMs = Number(process.env.HOLO_SHUTDOWN_TIMEOUT_MS ?? 8_000);
// 接单侧最多占用总时限的这一比例，剩下的留给云任务收尾与日志冲刷
const HTTP_CLOSE_SHARE = 0.6;
// 到期断开在途连接后，给应用层收尾（中止上游、释放预留、补日志）留的时间
const REQUEST_SETTLE_MS = 500;

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// 正常关闭先完成时，立刻移除超时定时器，避免空闲进程被自己的兜底计时器强退。
async function waitForClose(closing, timeoutMs) {
  let timer;
  try {
    await Promise.race([closing, new Promise((resolve) => { timer = setTimeout(resolve, timeoutMs); })]);
  } finally {
    clearTimeout(timer);
  }
}

/** 关停的一步：失败只记日志并继续往下走，不让任何一步把整个关停卡死 */
async function step(name, action) {
  try {
    await action();
    console.log(`[shutdown] ${name} 完成`);
  } catch (error) {
    console.error(`[shutdown] ${name} 失败（继续关停）: ${describeError(error)}`);
  }
}

/**
 * 优雅关停（D2，2026-12-19 后端优化执行包）：
 *   1. 不再接收新连接（空闲的 keep-alive 连接立即关闭，在途请求允许做完）；
 *      等待到期仍在途的请求主动断开，并等它们的收尾跑完——中止上游、释放额度预留、
 *      补写调用日志。数据库必须等这些做完才关（见下方实锤说明）；
 *   2. 云任务停止领取，等在途任务结束；超时则中止并把任务交还队列，下次启动立即可领；
 *   3. 停定时器、冲刷日志缓冲；
 *   4. 最后才关数据库——关库之后不再有任何后台写入。
 * 整段幂等：关停期间重复收到的终止信号只记一行日志，不会重复执行。
 */
let shutdownStarted = false;
async function gracefulShutdown(signal) {
  if (shutdownStarted) {
    console.log(`\n[${signal}] 关停已在进行中，忽略重复信号`);
    return;
  }
  shutdownStarted = true;
  const deadline = Date.now() + shutdownTimeoutMs;
  console.log(`\n[${signal}] 正在关闭（最多等待 ${shutdownTimeoutMs}ms）`);

  // 兜底：任何一步意外挂起，也在宽限期内退出（此时在途任务交由租约恢复，日志可能丢最后一批）
  const watchdog = setTimeout(() => {
    console.error("[shutdown] 关停超时，强制退出");
    process.exit(1);
  }, shutdownTimeoutMs + 2_000);

  // 1) 停止接单：空闲连接立即关闭，在途请求允许做完
  const closing = new Promise((resolve) => server.close(() => resolve()));
  server.closeIdleConnections?.();
  await waitForClose(closing, Math.floor(shutdownTimeoutMs * HTTP_CLOSE_SHARE));

  // 等待到期仍在途的请求：主动断开（客户端看到连接中断，可重试），并给它们的收尾留出时间。
  // 实锤（2026-12-19 流式回答进行到一半时关停）：此前到期后直接往下走到关库，流式回答
  // 结束时才去释放额度预留——数据库已关，报错、预留残留、调用日志写不进去。
  await step("in-flight-requests", async () => {
    server.closeAllConnections?.();
    await waitForClose(closing, REQUEST_SETTLE_MS);
    // 连接都断了，应用层的收尾（中止上游 → 释放预留 → 补日志）在随后几个 tick 内完成
    await sleep(REQUEST_SETTLE_MS);
  });

  // 2) 云任务收尾。app.cloudTaskShutdown 由应用层接线（AI1）；未接线时在途任务靠租约
  //    到期后在下次启动恢复，这里跳过。留 1 秒给后面的刷日志与关库。
  await step("cloud-tasks", async () => {
    if (typeof app.cloudTaskShutdown !== "function") return;
    await app.cloudTaskShutdown({ timeoutMs: Math.max(deadline - Date.now() - 1_000, 0) });
  });

  // 3) 公共句柄：停日志保留期清理与 step 过期清理定时器、冲刷请求日志缓冲
  await step("app-shutdown", async () => app.shutdown?.());

  // 4) 最后关库
  clearTimeout(watchdog);
  database.close();
  console.log("[DB] 数据库已关闭");
  // 让进程在日志冲刷完毕后自然退出（process.exit 会截断还没写完的管道输出）。
  // 兜底：关停后仍有句柄没放干净时，2 秒后强制退出并记为异常。
  process.exitCode = 0;
  const forceExit = setTimeout(() => {
    console.error("[shutdown] 关停后仍有句柄未释放，强制退出");
    process.exit(1);
  }, 2_000);
  forceExit.unref();
}

process.on("SIGINT", () => { void gracefulShutdown("SIGINT"); });
process.on("SIGTERM", () => { void gracefulShutdown("SIGTERM"); });
