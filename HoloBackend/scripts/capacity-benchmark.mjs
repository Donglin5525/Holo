#!/usr/bin/env node
/**
 * 容量基准（2026-12-22 P3-11）。完全隔离：临时库、合成请求、本机假模型，不连接任何真实服务。
 *
 * 注意口径：这是「合成负载基准」，不是真实生产容量。线上日常峰值没有可靠的全量记录，
 * 所以结果只用于回答「在同样的机器上，这套架构在各混合负载下的延迟分布与瓶颈在哪」，
 * 以及给后续版本做前后对照。不要把它写成「可支撑 X 用户」。
 *
 * 负载混合（可调权重）：
 *   短请求（健康 / 发布状态）  40%
 *   普通短对话（假模型 50ms）  20%
 *   流式对话（分 10 帧送出）   10%
 *   AI 长请求（假模型 2s）     10%
 *   并发额度结算（多设备同时记一笔并结算） 10%
 *   数据库写入（产品事件批量上报）         10%
 * 运行中段会触发一次周期清理与一次在线备份（备份期间请求）。
 *
 * 记录：吞吐、P50 / P95 / P99、事件循环延迟、请求超时率、错误率、内存、清理与备份耗时。
 * 数据库锁等待：better-sqlite3 在进程内同步执行，没有跨进程等待，锁等待体现为事件循环
 * 被同步写阻塞的时间——由「事件循环延迟 P99 / 最大值」反映，不单独造数。
 *
 * 用法：node scripts/capacity-benchmark.mjs [--duration 20] [--concurrency 20] [--json]
 */
import { monitorEventLoopDelay, performance } from "node:perf_hooks";
import { mkdtempSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { serve } from "@hono/node-server";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";

const MIX = [
  { kind: "short", weight: 40 },
  { kind: "chat", weight: 20 },
  { kind: "stream", weight: 10 },
  { kind: "long", weight: 10 },
  { kind: "settle", weight: 10 },
  { kind: "write", weight: 10 },
];
const REQUEST_TIMEOUT_MS = 30_000;

function pickKind() {
  const total = MIX.reduce((sum, item) => sum + item.weight, 0);
  let roll = Math.random() * total;
  for (const item of MIX) {
    roll -= item.weight;
    if (roll <= 0) return item.kind;
  }
  return "short";
}

function percentile(sorted, ratio) {
  if (sorted.length === 0) return null;
  return sorted[Math.min(sorted.length - 1, Math.floor(ratio * sorted.length))];
}

/// 假模型：普通 50ms；长请求 2s；流式 10 帧每帧 30ms
function fakeProvider() {
  const complete = async (request) => {
    const long = request.purpose === "analysis";
    await new Promise((resolve) => setTimeout(resolve, long ? 2000 : 50));
    return {
      choices: [{ index: 0, message: { role: "assistant", content: JSON.stringify({ ok: true, long }) }, finish_reason: "stop" }],
      usage: { prompt_tokens: 120, completion_tokens: long ? 900 : 40 },
    };
  };
  async function* stream() {
    for (let index = 0; index < 10; index += 1) {
      await new Promise((resolve) => setTimeout(resolve, 30));
      yield { choices: [{ index: 0, delta: { content: `帧${index}` } }] };
    }
    yield { choices: [{ index: 0, delta: {}, finish_reason: "stop" }], usage: { prompt_tokens: 100, completion_tokens: 60 } };
  }
  return { complete, stream };
}

export async function runBenchmark({ durationSeconds = 20, concurrency = 20, devices = 200, keepDir = false } = {}) {
  const workDir = mkdtempSync(join(tmpdir(), "holo-capacity-"));
  const database = createDatabase({ dbPath: join(workDir, "capacity.db") });
  const grantPlus = database.db.prepare(
    `INSERT OR REPLACE INTO subscription_acceptance_overrides (device_id, tier, updated_at) VALUES (?, 'plus', CURRENT_TIMESTAMP)`,
  );
  for (let index = 0; index < devices; index += 1) grantPlus.run(`load-device-${index}`);
  const route = { provider: "benchmark", model: "synthetic", temperature: 0, maxTokens: 256,
    requestLimits: { perMinute: 100000, perDay: 1000000 } };
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    aiCallLogs: { enabled: true },
    limits: { chatRequestsPerMinute: 1_000_000, chatRequestsPerDay: 10_000_000,
      productEventUploadsPerMinute: 1_000_000, productEventUploadsPerDay: 10_000_000 },
    routes: { chat: route, analysis: route },
    providerOverrides: [["benchmark", fakeProvider()]],
  });
  const server = serve({ fetch: app.fetch, port: 0, hostname: "127.0.0.1" });
  await new Promise((resolve) => server.listening ? resolve() : server.on("listening", resolve));
  const baseUrl = `http://127.0.0.1:${server.address().port}`;

  const loopDelay = monitorEventLoopDelay({ resolution: 1 });
  loopDelay.enable();
  const rssStart = process.memoryUsage().rss;
  let rssPeak = rssStart;
  const rssSampler = setInterval(() => { rssPeak = Math.max(rssPeak, process.memoryUsage().rss); }, 200);

  const latencies = {};
  const errors = {};
  const timeouts = {};
  let inFlight = 0;
  let peakInFlight = 0;
  let completed = 0;
  const record = (kind, ms, status) => {
    (latencies[kind] ??= []).push(ms);
    if (status === "timeout") timeouts[kind] = (timeouts[kind] ?? 0) + 1;
    else if (status >= 500) errors[kind] = (errors[kind] ?? 0) + 1;
    completed += 1;
  };
  const json = (method, path, body, deviceId) => fetch(baseUrl + path, {
    method, signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
    headers: { "content-type": "application/json", "x-holo-device-id": deviceId, "x-holo-quota-mode": "credits" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });

  async function one(kind, deviceId) {
    const startedAt = performance.now();
    let response;
    try {
      switch (kind) {
        case "short":
          response = await json("GET", Math.random() < 0.7 ? "/v1/health" : "/v1/release/status", undefined, deviceId);
          break;
        case "chat":
          response = await json("POST", "/v1/ai/chat/completions",
            { messages: [{ role: "user", content: `合成请求 ${Math.random()}` }], usageActionId: `cap-${deviceId}-${Math.random()}` }, deviceId);
          break;
        case "stream":
          response = await json("POST", "/v1/ai/chat/completions",
            { messages: [{ role: "user", content: `合成流式 ${Math.random()}` }], stream: true, usageActionId: `cap-${deviceId}-${Math.random()}` }, deviceId);
          break;
        case "long":
          response = await json("POST", "/v1/ai/chat/completions",
            { messages: [{ role: "user", content: `合成长请求 ${Math.random()}` }], purpose: "analysis", usageActionId: `cap-${deviceId}-${Math.random()}` }, deviceId);
          break;
        case "settle": {
          // 并发额度结算：同一时刻多设备各记一笔并立即结算（走真实的预留 → 提交路径）
          response = await json("POST", "/v1/ai/chat/completions",
            { messages: [{ role: "user", content: `合成结算 ${Math.random()}` }], usageActionId: `settle-${deviceId}-${Math.random()}` }, deviceId);
          break;
        }
        case "write":
          response = await json("POST", "/v1/product/events", {
            events: Array.from({ length: 5 }, (_, index) => ({
              id: crypto.randomUUID(), name: "app_session_start", timestampMs: Date.now() - index,
              params: { synthetic: "1" }, appVersion: "benchmark",
            })),
          }, deviceId);
          break;
      }
      await response.arrayBuffer();
      record(kind, performance.now() - startedAt, response.status);
    } catch (error) {
      const timedOut = error?.name === "TimeoutError" || error?.name === "AbortError";
      record(kind, performance.now() - startedAt, timedOut ? "timeout" : 500);
    }
  }

  const maintenance = {};
  const durationMs = durationSeconds * 1000;
  const startedAt = performance.now();
  const maintenanceAt = durationMs / 2;
  let maintenanceDone = false;
  const worker = async (index) => {
    while (performance.now() - startedAt < durationMs) {
      if (!maintenanceDone && performance.now() - startedAt >= maintenanceAt) {
        maintenanceDone = true;
        const cleanupStarted = performance.now();
        await app.logRetention.runNow();
        maintenance.cleanupMs = performance.now() - cleanupStarted;
        const backupStarted = performance.now();
        await database.db.backup(join(workDir, "during-load.db"));
        maintenance.backupMs = performance.now() - backupStarted;
        maintenance.backupBytes = statSync(join(workDir, "during-load.db")).size;
      }
      inFlight += 1;
      peakInFlight = Math.max(peakInFlight, inFlight);
      try {
        await one(pickKind(), `load-device-${index % devices}`);
      } finally {
        inFlight -= 1;
      }
    }
  };
  await Promise.all(Array.from({ length: concurrency }, (_, index) => worker(index)));
  const wallMs = performance.now() - startedAt;
  loopDelay.disable();
  clearInterval(rssSampler);
  await new Promise((resolve) => server.close(resolve));
  app.shutdown?.();
  database.db.close();
  if (!keepDir) rmSync(workDir, { recursive: true, force: true });

  const summarize = (values) => {
    const sorted = [...values].sort((a, b) => a - b);
    return { count: values.length, p50Ms: percentile(sorted, 0.5), p95Ms: percentile(sorted, 0.95), p99Ms: percentile(sorted, 0.99), maxMs: sorted.at(-1) ?? null };
  };
  const all = Object.values(latencies).flat();
  return {
    synthetic: true,
    note: "合成负载基准，不是真实生产容量；模型为本机假模型，延迟不含真实供应商耗时",
    parameters: { durationSeconds, concurrency, devices, mix: MIX, requestTimeoutMs: REQUEST_TIMEOUT_MS },
    runtime: { node: process.version, platform: `${process.platform} ${process.arch}`, wallMs: Math.round(wallMs) },
    throughput: { completed, perSecond: Number((completed / (wallMs / 1000)).toFixed(1)), peakInFlight },
    latency: { overall: summarize(all), byKind: Object.fromEntries(Object.entries(latencies).map(([kind, values]) => [kind, summarize(values)])) },
    eventLoopDelayMs: {
      p50: Number((loopDelay.percentile(50) / 1e6).toFixed(2)),
      p95: Number((loopDelay.percentile(95) / 1e6).toFixed(2)),
      p99: Number((loopDelay.percentile(99) / 1e6).toFixed(2)),
      max: Number((loopDelay.max / 1e6).toFixed(2)),
    },
    errors: { byKind: errors, total: Object.values(errors).reduce((a, b) => a + b, 0),
      rate: completed > 0 ? Number((Object.values(errors).reduce((a, b) => a + b, 0) / completed).toFixed(4)) : null },
    timeouts: { byKind: timeouts, total: Object.values(timeouts).reduce((a, b) => a + b, 0) },
    memory: { rssStartBytes: rssStart, rssPeakBytes: rssPeak, growthBytes: rssPeak - rssStart },
    maintenanceDuringLoad: maintenance,
  };
}

function printSummary(report) {
  const { throughput, latency, eventLoopDelayMs: loop, errors, timeouts, memory, maintenanceDuringLoad: maintenance } = report;
  console.log(`合成容量基准（非真实生产容量）  ${report.parameters.durationSeconds}s × 并发 ${report.parameters.concurrency}`);
  console.log(`完成 ${throughput.completed} 次请求，${throughput.perSecond} 次/秒，峰值在途 ${throughput.peakInFlight}`);
  console.log(`总体延迟 ms：P50 ${latency.overall.p50Ms?.toFixed(1)}  P95 ${latency.overall.p95Ms?.toFixed(1)}  P99 ${latency.overall.p99Ms?.toFixed(1)}  最大 ${latency.overall.maxMs?.toFixed(1)}`);
  for (const [kind, entry] of Object.entries(latency.byKind)) {
    console.log(`  ${kind.padEnd(8)} ${String(entry.count).padStart(6)} 次  P50 ${entry.p50Ms?.toFixed(1)}  P95 ${entry.p95Ms?.toFixed(1)}  P99 ${entry.p99Ms?.toFixed(1)}`);
  }
  console.log(`事件循环延迟 ms：P50 ${loop.p50}  P95 ${loop.p95}  P99 ${loop.p99}  最大 ${loop.max}`);
  console.log(`错误 ${errors.total}（${errors.rate}）  超时 ${timeouts.total}`);
  console.log(`内存 RSS：起始 ${(memory.rssStartBytes / 1048576).toFixed(1)} MiB，峰值 ${(memory.rssPeakBytes / 1048576).toFixed(1)} MiB`);
  if (maintenance.cleanupMs != null) console.log(`负载期间：周期清理 ${maintenance.cleanupMs.toFixed(1)} ms，在线备份 ${maintenance.backupMs?.toFixed(1)} ms（${(maintenance.backupBytes / 1048576).toFixed(2)} MiB）`);
}

async function main() {
  const args = process.argv.slice(2);
  const options = { durationSeconds: 20, concurrency: 20, json: false };
  for (let index = 0; index < args.length; index += 1) {
    if (args[index] === "--duration") options.durationSeconds = Number(args[++index]);
    else if (args[index] === "--concurrency") options.concurrency = Number(args[++index]);
    else if (args[index] === "--json") options.json = true;
    else throw new Error(`未知参数: ${args[index]}`);
  }
  const report = await runBenchmark(options);
  if (options.json) console.log(JSON.stringify(report, null, 2)); else printSummary(report);
}

if (process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href) {
  main().catch((error) => { console.error(error); process.exitCode = 1; });
}
