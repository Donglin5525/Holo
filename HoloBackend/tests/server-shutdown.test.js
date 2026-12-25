// AI2 · D2 服务关停与重启恢复（2026-12-19 后端优化执行包，验收 D2-01 / D2-02）
//
// 两层验证：
//   进程级——启动真实的 src/server.js（临时文件库、mock 供应商、随机端口、不加载本机 .env），
//            连续发两次终止信号，核对退出码、关停日志与数据库状态；
//   模块级——云任务调度器的关停：停止领取、等在途、超时中止并交还队列、幂等。
// 全部为合成数据与测试密钥，不访问任何真实供应商、推送或生产库。
import assert from "node:assert/strict";
import { test } from "node:test";
import { randomBytes } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawn } from "node:child_process";
import net from "node:net";
import http from "node:http";
import { fileURLToPath } from "node:url";
import Database from "better-sqlite3";

import { createDatabase } from "../src/db/database.js";
import { createCloudAnalysisTaskStore } from "../src/agent/cloudAnalysisTaskStore.js";
import { createCloudAnalysisExecutor } from "../src/agent/cloudAnalysisExecutor.js";
import { createQuotaActionLedgerStore } from "../src/usage/quotaActionLedgerStore.js";
import { readinessCheck } from "../scripts/readiness-check.mjs";
import { completion, makeClock, VALID_DIGEST, VALID_INSIGHT } from "./fixtures/cloudTaskTestKit.js";

const BACKEND = fileURLToPath(new URL("..", import.meta.url));
const KEY = randomBytes(32).toString("base64");
const LEASE_MS = 30_000;
const D1_COLUMNS = `
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN quota_mode TEXT;
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN claim_generation INTEGER NOT NULL DEFAULT 0;
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN lease_until_ms INTEGER;
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN attempt_count INTEGER NOT NULL DEFAULT 0;
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN next_run_at_ms INTEGER;
`;

/** D1 迁移（#36）已落地时直接用；只有库里还没有这些列（比如对照旧结构）才手工补上 */
function ensureD1Columns(db) {
  const columns = new Set(db.prepare("PRAGMA table_info(agent_cloud_analysis_tasks)").all().map((column) => column.name));
  if (!columns.has("quota_mode")) db.exec(D1_COLUMNS);
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function withTempDir(run) {
  const dir = mkdtempSync(join(tmpdir(), "holo-d2-"));
  try {
    return await run(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true }); // 本测试自己创建的临时目录
  }
}

function freePort() {
  return new Promise((resolve, reject) => {
    const probe = net.createServer();
    probe.once("error", reject);
    probe.listen(0, "127.0.0.1", () => {
      const { port } = probe.address();
      probe.close(() => resolve(port));
    });
  });
}

/** 子进程环境：显式指向一个不存在的 .env，确保不加载本机真实密钥，全部走 mock 供应商 */
function serverEnv(dir, port) {
  return {
    PATH: process.env.PATH,
    HOME: process.env.HOME,
    NODE_ENV: "test",
    DOTENV_CONFIG_PATH: join(dir, "no-dotenv"),
    PORT: String(port),
    HOLO_DB_PATH: join(dir, "holo.db"),
    HOLO_CLOUD_ANALYSIS_ENCRYPTION_KEY: KEY,
    HOLO_SHUTDOWN_TIMEOUT_MS: "3000",
    // 摘要任务走后台预算池；本测试要观察的是关停行为，把（测试进程内的）预算放宽，
    // 避免几百个合成任务先被预算守卫挡下（那是另一个已验证的正确行为）
    HOLO_BACKGROUND_DAILY_CNY: "1000",
    HOLO_BACKGROUND_MONTHLY_CNY: "1000",
    HOLO_BACKGROUND_GLOBAL_DAILY_CNY: "1000",
    HOLO_BACKGROUND_GLOBAL_MONTHLY_CNY: "1000",
  };
}

function startServer(dir, port, extraEnv = {}) {
  const child = spawn(process.execPath, ["src/server.js"], { cwd: BACKEND, env: { ...serverEnv(dir, port), ...extraEnv } });
  const output = { stdout: "", stderr: "" };
  child.stdout.on("data", (chunk) => { output.stdout += chunk; });
  child.stderr.on("data", (chunk) => { output.stderr += chunk; });
  const exited = new Promise((resolve) => child.once("exit", (code, signal) => resolve({ code, signal })));
  return { child, output, exited };
}

async function waitHealthy(port, output) {
  for (let i = 0; i < 300; i += 1) {
    if (output.stdout.includes("listening")) {
      try {
        const response = await fetch(`http://127.0.0.1:${port}/v1/health`);
        if (response.status === 200) return response.json();
      } catch {
        // 端口还没就绪，继续等
      }
    }
    await sleep(20);
  }
  throw new Error(`服务未在限时内就绪：${output.stderr.slice(0, 300)}`);
}

/** 带期限的等待：正常完成时清掉计时器，不让它拖住测试进程收场 */
const withTimeout = (promise, ms, label) => new Promise((resolve, reject) => {
  const timer = setTimeout(() => reject(new Error(`${label} 超时`)), ms);
  promise.then(
    (value) => { clearTimeout(timer); resolve(value); },
    (error) => { clearTimeout(timer); reject(error); },
  );
});

function seedDatabase(dir, { queued = 0, expiredRunning = 0, futureRunning = 0 }) {
  const database = createDatabase({ dbPath: join(dir, "holo.db") });
  ensureD1Columns(database.db); // 用真实迁移；库里没有调度列时才手工补
  const store = createCloudAnalysisTaskStore(database.db, { encryptionKey: KEY });
  const seed = (deviceId) => {
    const task = store.create({ deviceId, question: "replay_digest", taskType: "replay_digest" });
    store.attachSnapshot({ id: task.id, snapshot: JSON.stringify({ oldDigest: "合成旧摘要" }) });
    return task;
  };
  for (let i = 0; i < queued; i += 1) seed(`device-queued-${i}`);
  for (let i = 0; i < expiredRunning; i += 1) {
    const task = seed(`device-expired-${i}`);
    store.claim(task.id, { now: Date.now() - LEASE_MS - 5_000, leaseMs: LEASE_MS }); // 租约早已到期的「在途」任务
  }
  for (let i = 0; i < futureRunning; i += 1) {
    const task = seed(`device-future-${i}`);
    store.claim(task.id, { now: Date.now(), leaseMs: 3_600_000 }); // 租约仍有效：可能在别的实例手里
  }
  database.close();
}

const statusCounts = (dir) => {
  const db = new Database(join(dir, "holo.db"), { readonly: true });
  try {
    return Object.fromEntries(db.prepare("SELECT status, COUNT(*) AS n FROM agent_cloud_analysis_tasks GROUP BY status").all().map((row) => [row.status, row.n]));
  } finally {
    db.close();
  }
};

// ============================================================================

test("D2 空闲进程使用默认 8 秒宽限期时正常退出", async () => withTempDir(async (dir) => {
  const port = await freePort();
  const { child, output, exited } = startServer(dir, port, { HOLO_SHUTDOWN_TIMEOUT_MS: undefined });
  try {
    await waitHealthy(port, output);
    child.kill("SIGTERM");
    const result = await withTimeout(exited, 12_000, "默认关停");
    assert.match(output.stdout, /8000ms/);
    assert.equal(result.code, 0, output.stderr);
    assert.doesNotMatch(output.stderr, /强制退出/);
  } finally {
    if (child.exitCode === null) child.kill("SIGKILL");
  }
}));

test("D2-01 真实进程：有排队与在途任务时连续发两次终止信号 → 只关停一次、正常退出、数据库完好", async () => withTempDir(async (dir) => {
  seedDatabase(dir, { queued: 300 });
  const port = await freePort();
  const { child, output, exited } = startServer(dir, port);
  const health = await waitHealthy(port, output);
  assert.deepEqual(health, { ok: true, service: "holo-ai-gateway" });

  // 同时有请求在途：并发打一批健康请求，紧接着发两种终止信号（不同信号不会被系统合并）
  const inFlight = Promise.allSettled(Array.from({ length: 20 }, () => fetch(`http://127.0.0.1:${port}/v1/health`)));
  child.kill("SIGTERM");
  child.kill("SIGINT");
  await inFlight;

  const result = await withTimeout(exited, 20_000, "进程退出");
  assert.equal(result.code, 0, `退出码应为 0（signal=${result.signal}）\n${output.stderr.slice(0, 600)}`);
  assert.equal(output.stdout.match(/正在关闭/g)?.length, 1, "关停流程只执行一次");
  assert.equal(output.stdout.match(/忽略重复信号/g)?.length, 1, "第二次信号被忽略且留痕");
  assert.ok(output.stdout.includes("app-shutdown 完成"), "刷日志与停定时器在关库之前完成");
  assert.ok(output.stdout.indexOf("app-shutdown 完成") < output.stdout.indexOf("数据库已关闭"), "先刷日志、后关库");
  assert.ok(!/uncaught|UnhandledPromiseRejection|Error:/.test(output.stderr), `不应有未捕获异常：${output.stderr.slice(0, 300)}`);

  // 数据库完好；已完成的任务不丢，其余仍在队列里等下次启动
  const after = statusCounts(dir);
  assert.equal((after.completed ?? 0) + (after.queued ?? 0) + (after.running ?? 0), 300);
  const report = readinessCheck({ dbPath: join(dir, "holo.db"), config: { routes: {}, cloudAnalysisEncryptionKey: KEY } });
  assert.equal(report.checks.find((check) => check.name === "database").ok, true);
  console.log(`[D2-01] 关停时任务分布：${JSON.stringify(after)}`);
}));

test("D2-02 压入任务后重启：租约已到期的被恢复执行，租约仍有效的不动；再次关停重启不重复", async () => withTempDir(async (dir) => {
  seedDatabase(dir, { queued: 3, expiredRunning: 2, futureRunning: 1 });

  // 第一次启动：排队 3 + 租约过期 2 = 5 个被处理；租约仍有效的 1 个保持 running
  const firstPort = await freePort();
  const first = startServer(dir, firstPort);
  await waitHealthy(firstPort, first.output);
  await sleep(1_500);
  let counts = statusCounts(dir);
  assert.equal(counts.completed, 5, `首轮应完成 5 个：${JSON.stringify(counts)}`);
  assert.equal(counts.running, 1, "租约仍有效的任务不被重排");
  first.child.kill("SIGTERM");
  assert.equal((await withTimeout(first.exited, 20_000, "第一次退出")).code, 0);

  // 第二次启动：已完成的不重跑，租约仍有效的仍不动
  const secondPort = await freePort();
  const second = startServer(dir, secondPort);
  await waitHealthy(secondPort, second.output);
  await sleep(1_200);
  counts = statusCounts(dir);
  assert.deepEqual(counts, { completed: 5, running: 1 });
  second.child.kill("SIGTERM");
  assert.equal((await withTimeout(second.exited, 20_000, "第二次退出")).code, 0);
  assert.equal(readinessCheck({ dbPath: join(dir, "holo.db"), config: { routes: {}, cloudAnalysisEncryptionKey: KEY } }).ok, true);
}));

test("D2-02 模块级：关停时在途任务超时 → 中止并交还队列，下次启动立即接上且额度只扣一次", async () => withTempDir(async (dir) => {
  const database = createDatabase({ dbPath: join(dir, "drain.db") });
  ensureD1Columns(database.db);
  const store = createCloudAnalysisTaskStore(database.db, { encryptionKey: KEY });
  const clock = makeClock(Date.now());
  const ledger = createQuotaActionLedgerStore(database.db, { now: () => new Date(clock.now()) });
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  const providers = new Map([
    ["deepseek", { complete: async () => { throw new Error("基础路由不应被调用"); } }],
    ["qwen", { complete: async () => { await gate; return completion(VALID_INSIGHT); } }],
  ]);
  const make = (vendors) => createCloudAnalysisExecutor({
    taskStore: store,
    providers: vendors ?? providers,
    route: { provider: "deepseek", model: "deepseek-flash" },
    insightRoute: { provider: "qwen", model: "qwen3.7-flash", maxTokens: 4096 },
    clock,
    log: () => {},
    quotaLedger: ledger,
    entitlementResolver: { resolve: () => ({ usageSubjectId: "purchase:drain", tier: "free" }) },
    scheduling: { leaseMs: LEASE_MS },
    injectedQuestionTimeResolver: { resolveQuestionTime: async () => null },
  });

  const task = store.create({ deviceId: "drain", question: "本月", taskType: "period_replay" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify({ periodType: "weekly" }) });
  const first = make();
  const firstRun = first.run(task.id, { quotaMode: "legacy" });
  for (let i = 0; i < 200 && !database.db.prepare("SELECT status FROM quota_action_ledger").get(); i += 1) {
    await new Promise((resolve) => setImmediate(resolve));
  }
  assert.equal(store.get(task.id).status, "running");

  // 关停：在途任务迟迟不结束，超过期限后被中止并交还队列
  const drained = await first.shutdown({ timeoutMs: 50 });
  assert.deepEqual(drained, { timedOut: true, aborted: 1, remaining: 0 });
  await firstRun;
  const row = store.get(task.id);
  assert.equal(row.status, "queued", "交还队列");
  assert.equal(row.lease_until_ms, null, "租约清空：下次启动立即可领，不必等租约到期");
  assert.equal(database.db.prepare("SELECT COUNT(*) AS n FROM quota_action_ledger").get().n, 0, "中止后释放预留");
  // 关停幂等；关停后不再接单：唤起立即如实返回任务当前状态（仍在队列里）
  assert.deepEqual(await first.shutdown({ timeoutMs: 50 }), { timedOut: false, aborted: 0, remaining: 0 });
  assert.equal(await first.run(task.id), "queued");

  // 下次启动：接上并完成，额度只扣一次
  release();
  const second = make(new Map([
    ["deepseek", { complete: async () => { throw new Error("基础路由不应被调用"); } }],
    ["qwen", { complete: async () => completion(VALID_INSIGHT) }],
  ]));
  second.resume();
  assert.equal(await second.quiesce().then(() => store.get(task.id).status), "completed");
  const rows = database.db.prepare("SELECT status FROM quota_action_ledger").all();
  assert.deepEqual(rows, [{ status: "committed" }]);
  await second.shutdown({ timeoutMs: 1_000 });
  database.close();
}));

test("D2-02 模块级：在途任务在期限内结束 → 不中止、正常完成，随后才关停", async () => withTempDir(async (dir) => {
  const database = createDatabase({ dbPath: join(dir, "drain-ok.db") });
  const store = createCloudAnalysisTaskStore(database.db, { encryptionKey: KEY });
  const executor = createCloudAnalysisExecutor({
    taskStore: store,
    providers: new Map([["deepseek", {}], ["qwen", { complete: async () => { await sleep(30); return completion(VALID_DIGEST); } }]]),
    route: { provider: "deepseek", model: "deepseek-flash" },
    insightRoute: { provider: "qwen", model: "qwen3.7-flash", maxTokens: 4096 },
    clock: makeClock(Date.now()),
    log: () => {},
    injectedQuestionTimeResolver: { resolveQuestionTime: async () => null },
  });
  const task = store.create({ deviceId: "drain-ok", question: "replay_digest", taskType: "replay_digest" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify({ oldDigest: "合成旧摘要" }) });
  const running = executor.run(task.id);
  for (let i = 0; i < 200 && store.get(task.id).status !== "running"; i += 1) {
    await new Promise((resolve) => setImmediate(resolve));
  }
  assert.equal(store.get(task.id).status, "running", "任务已被领取、正在执行");

  // 关停开始后才唤起的任务不再领取：如实返回 queued，任务留在队列里交给下次启动
  const lateTask = store.create({ deviceId: "drain-late", question: "replay_digest", taskType: "replay_digest" });
  store.attachSnapshot({ id: lateTask.id, snapshot: JSON.stringify({ oldDigest: "合成旧摘要" }) });
  const shutdownStarted = executor.shutdown({ timeoutMs: 2_000 });
  assert.equal(await executor.run(lateTask.id), "queued");

  assert.deepEqual(await shutdownStarted, { timedOut: false, aborted: 0, remaining: 0 });
  assert.equal(await running, "completed");
  assert.equal(store.get(task.id).status, "completed");
  assert.equal(store.get(lateTask.id).status, "queued");
  database.close();
}));

/** 本机慢速供应商桩（127.0.0.1，零外网）：所有请求先等一阵再回；流式请求按块慢慢发 */
async function startSlowUpstream({ delayMs, chunkMs, chunks }) {
  const port = await freePort();
  const seen = { cloudTasks: 0, streams: 0, streamAborted: 0 };
  const server = http.createServer((request, response) => {
    let body = "";
    request.on("data", (chunk) => { body += chunk; });
    request.on("end", () => {
      // 请求到达桩即计数：被中止的请求也已经发出（可能已计费），不能因为连接后来断了就不算
      if (/oldDigest/.test(body)) seen.cloudTasks += 1; // 摘要任务的素材
      setTimeout(() => {
        if (response.writableEnded || response.destroyed) return;
        if (!/"stream"\s*:\s*true/.test(body)) {
          response.writeHead(200, { "content-type": "application/json" });
          response.end(JSON.stringify({
            choices: [{ index: 0, message: { role: "assistant", content: "桩回答" }, finish_reason: "stop" }],
            usage: { prompt_tokens: 10, completion_tokens: 3 },
          }));
          return;
        }
        seen.streams += 1;
        response.writeHead(200, { "content-type": "text/event-stream" });
        let sent = 0;
        const timer = setInterval(() => {
          sent += 1;
          if (response.writableEnded) { clearInterval(timer); return; }
          if (sent > chunks) {
            response.write("data: [DONE]\n\n");
            response.end();
            clearInterval(timer);
            return;
          }
          response.write(`data: ${JSON.stringify({ choices: [{ delta: { content: `块${sent}` } }] })}\n\n`);
        }, chunkMs);
        response.on("close", () => {
          clearInterval(timer);
          if (!response.writableEnded) seen.streamAborted += 1; // 服务关停时中止了这次上游调用
        });
      }, delayMs);
    });
  });
  await new Promise((resolve) => server.listen(port, "127.0.0.1", resolve));
  return { server, port, seen };
}

/** 发起流式聊天请求；onChunk 在每到达一块时被调用 */
function openChatStream(port, onChunk) {
  return new Promise((resolve) => {
    const request = http.request({
      host: "127.0.0.1", port, method: "POST", path: "/v1/ai/chat/completions",
      headers: { "content-type": "application/json", "x-holo-device-id": "11111111-2222-4333-8444-555555555555" },
    }, (response) => {
      const state = { status: response.statusCode, chunks: 0, how: null };
      response.on("data", () => { state.chunks += 1; onChunk(state); });
      const finish = (how) => { if (!state.how) { state.how = how; resolve(state); } };
      response.on("end", () => finish("end"));
      response.on("aborted", () => finish("aborted"));
      response.on("close", () => finish("close"));
      response.on("error", () => finish("error"));
    });
    request.on("error", () => resolve({ status: 0, chunks: 0, how: "error" }));
    request.end(JSON.stringify({ messages: [{ role: "user", content: "讲一个长一点的故事" }], stream: true }));
  });
}

/** 只等待已收到终止信号的服务进程退出（信号由调用方按场景发送），并把标准错误并入输出便于检索 */
const stopServer = async (running, label) => {
  const result = await withTimeout(running.exited, 20_000, label);
  running.output.stdout += running.output.stderr;
  return result;
};

test("D2-01 真实在途：流式回答进行到一半、云任务在途与排队、批量日志同时存在时关停 → 收尾跑完才关库，重启不丢不重", async () => withTempDir(async (dir) => {
  const upstream = await startSlowUpstream({ delayMs: 1_500, chunkMs: 300, chunks: 12 });
  // 所有模型调用都指向本机桩；显式清空真实密钥变量，保证零外网
  const toStub = {
    HOLO_CHAT_PROVIDER: "qwen", HOLO_CHAT_MODEL: "stub-model",
    QWEN_BASE_URL: `http://127.0.0.1:${upstream.port}/v1`, QWEN_API_KEY: "test-key",
    DEEPSEEK_API_KEY: "", DASHSCOPE_API_KEY: "", MOONSHOT_API_KEY: "", ZHIPU_API_KEY: "",
  };
  try {
    seedDatabase(dir, { queued: 6 }); // 摘要任务：关停时有的在途、有的排队
    const port = await freePort();
    const first = startServer(dir, port, toStub);
    await waitHealthy(port, first.output);

    // 流式回答收到第 2 块时，立刻连发两种终止信号
    let markSecondChunk;
    const secondChunk = new Promise((resolve) => { markSecondChunk = resolve; });
    const stream = openChatStream(port, (state) => { if (state.chunks === 2) markSecondChunk(); });
    await withTimeout(secondChunk, 10_000, "流式首块");

    first.child.kill("SIGTERM");
    first.child.kill("SIGINT");
    const streamResult = await withTimeout(stream, 15_000, "流式结束");
    const exit = await stopServer(first, "关停退出");

    // 进程干净退出、只关停一次、顺序正确、没有「数据库已关」类报错
    assert.equal(exit.code, 0, `退出码应为 0（signal=${exit.signal}）\n${first.output.stderr.slice(0, 600)}`);
    const log = first.output.stdout;
    assert.equal(log.match(/正在关闭/g)?.length, 1);
    assert.equal(log.match(/忽略重复信号/g)?.length, 1, `关停相关日志：${log.split("\n").filter((line) => /信号|关闭|shutdown/.test(line)).join(" | ")}`);
    const order = ["in-flight-requests 完成", "cloud-tasks 完成", "app-shutdown 完成", "数据库已关闭"]
      .map((marker) => log.indexOf(marker));
    assert.ok(order.every((index) => index >= 0), `关停步骤齐全：${order}`);
    assert.ok(order.every((index, i) => i === 0 || index > order[i - 1]), `先收尾、后关库：${order}`);
    assert.ok(!/database connection is not open|SQLITE_ERROR|未捕获|uncaught/i.test(log + first.output.stderr),
      "在途请求的收尾必须在关库之前完成");

    // 流式回答在等待期限到达后被断开（客户端可重试），上游调用随之被中止
    assert.equal(streamResult.status, 200);
    assert.ok(streamResult.chunks >= 2, "收到过部分回答");
    assert.notEqual(streamResult.how, "end", "期限到了仍未结束的流式回答被断开");
    assert.equal(upstream.seen.streamAborted, 1, "上游调用被中止，不是等它自然结束");

    // 关库前收尾已跑完：额度预留已释放、这条流式调用的日志已写完整
    let db = new Database(join(dir, "holo.db"), { readonly: true });
    assert.equal(db.prepare("SELECT COUNT(*) AS n FROM quota_action_ledger WHERE status = 'reserved'").get().n, 0, "流式请求的额度预留已释放");
    const streamLog = db.prepare("SELECT duration_ms FROM ai_call_logs WHERE is_stream = 1").all();
    assert.ok(streamLog.length >= 1, "流式调用有日志");
    assert.ok(streamLog.every((row) => row.duration_ms != null), "流式调用的日志在关库前已写完整");
    const afterStop = Object.fromEntries(db.prepare("SELECT status, COUNT(*) AS n FROM agent_cloud_analysis_tasks GROUP BY status").all().map((row) => [row.status, row.n]));
    db.close();
    assert.deepEqual(Object.keys(afterStop).sort(), ["completed", "queued"].sort(), `关停后只有已完成与排队：${JSON.stringify(afterStop)}`);

    // 重启：剩余任务接着做完全部完成；累计领取次数 = 实际发出的模型请求数（不丢不重）
    const secondPort = await freePort();
    const second = startServer(dir, secondPort, toStub);
    await waitHealthy(secondPort, second.output);
    for (let i = 0; i < 300; i += 1) {
      db = new Database(join(dir, "holo.db"), { readonly: true });
      const remaining = db.prepare("SELECT COUNT(*) AS n FROM agent_cloud_analysis_tasks WHERE status <> 'completed'").get().n;
      db.close();
      if (remaining === 0) break;
      await sleep(50);
    }
    second.child.kill("SIGTERM");
    const exit2 = await stopServer(second, "第二次退出");
    assert.equal(exit2.code, 0);
    db = new Database(join(dir, "holo.db"), { readonly: true });
    assert.deepEqual(
      db.prepare("SELECT status, COUNT(*) AS n FROM agent_cloud_analysis_tasks GROUP BY status").all(),
      [{ status: "completed", n: 6 }],
    );
    const claims = db.prepare("SELECT COALESCE(SUM(attempt_count), 0) AS n FROM agent_cloud_analysis_tasks").get().n;
    db.close();
    assert.equal(claims, upstream.seen.cloudTasks, "每次领取恰好发出一次模型请求");
    console.log(`[D2-01 在途] 关停时任务分布 ${JSON.stringify(afterStop)}；累计领取 ${claims} 次 = 上游请求 ${upstream.seen.cloudTasks} 次`);
  } finally {
    // 关掉桩的空闲 keep-alive 连接再关桩，否则测试进程要等到连接超时才能收场
    upstream.server.closeAllConnections?.();
    upstream.server.close();
    setTimeout(() => console.log("[收尾时仍活跃的资源]", JSON.stringify(process.getActiveResourcesInfo())), 1500).unref();
  }
}));
