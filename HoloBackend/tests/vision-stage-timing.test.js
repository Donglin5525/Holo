import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { createAdminLogStore } from "../src/admin/adminLogStore.js";
import { computeBusinessMetrics } from "../src/observability/businessEvents.js";

// 2026-12-22 P2-09：截图识别分阶段耗时——写进调用日志（只记毫秒与字节数），并按图片体积档汇总。

const HOUR = 3600 * 1000;
const NOW = Date.parse("2026-12-22T10:00:00.000Z");
const DEVICE = "device-vision-stage";

function jpegOf(bytes) {
  const header = Buffer.from([0xff, 0xd8, 0xff, 0xe0]);
  return Buffer.concat([header, Buffer.alloc(Math.max(bytes - header.length, 0), 1)]).toString("base64");
}

function stubProvider(delayMs) {
  return {
    async complete() {
      await new Promise((resolve) => setTimeout(resolve, delayMs));
      return {
        choices: [{ message: { role: "assistant", content: JSON.stringify({
          imageType: "receipt",
          confidence: 0.9,
          paymentChannel: "alipay",
          transactions: [{ amount: 12.5, description: "合成商品", categoryHint: "餐饮" }],
        }) } }],
        usage: { prompt_tokens: 10, completion_tokens: 5 },
      };
    },
  };
}

function makeApp(delayMs) {
  const database = createDatabase({ dbPath: ":memory:" });
  const adminLogStore = createAdminLogStore({ db: database.db });
  const app = createApp({
    database,
    adminLogStore,
    auth: { enforceAppAttest: false },
    aiCallLogs: { enabled: true },
    routes: {
      vision_extraction: { provider: "stub", model: "synthetic-vision", temperature: 0, maxTokens: 600,
        requestLimits: { perMinute: 100, perDay: 1000 } },
    },
    providerOverrides: [["stub", stubProvider(delayMs)]],
  });
  return { app, db: database.db };
}

test("真实路由：每个阶段耗时与图片字节数写进调用日志，响应正文不进日志", async () => {
  const { app, db } = makeApp(30);
  const response = await app.request("/v1/ai/vision/extract", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": DEVICE },
    body: JSON.stringify({ images: [jpegOf(300 * 1024)], text: "合成说明" }),
  });
  assert.equal(response.status, 200, await response.text());
  const row = db.prepare("SELECT stage_ms, image_bytes, request_summary, response_summary FROM ai_call_logs WHERE purpose = 'vision_extraction'").get();
  const stageMs = JSON.parse(row.stage_ms);
  assert.deepEqual(Object.keys(stageMs).sort(), ["model", "moderate", "preprocess", "receive", "validate"], "只收固定键");
  assert.ok(stageMs.model >= 20, `模型阶段应包含 30ms 的人工延迟，实际 ${stageMs.model}`);
  assert.equal(row.image_bytes, 300 * 1024);
  assert.equal(row.request_summary, null, "请求侧仍然不落正文");
  assert.equal(row.response_summary, null, "响应正文与说明文字不进日志");
  assert.equal(JSON.stringify(stageMs).includes("合成"), false);
});

test("指标：按用途与图片体积档给出各阶段 P50 / P95，小样本标注", () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const insert = database.db.prepare(`
    INSERT INTO ai_call_logs (device_id, call_type, purpose, provider, model, is_stream, stage_ms, image_bytes, duration_ms, created_at)
    VALUES (?, 'chat', ?, 'stub', 'm', 0, ?, ?, 900, datetime('now'))
  `);
  const summary = (modelMs) => JSON.stringify({ receive: 2, preprocess: 1, moderate: 0, model: modelMs, validate: 4 });
  insert.run(DEVICE, "vision_extraction", summary(1000), 100 * 1024);
  insert.run(DEVICE, "vision_extraction", summary(2000), 200 * 1024);
  insert.run(DEVICE, "vision_extraction", summary(9000), 250 * 1024);
  insert.run(DEVICE, "vision_extraction", summary(5000), 900 * 1024);
  insert.run(DEVICE, "vision_capture", "not json", null);
  insert.run(DEVICE, "chat", summary(1), 10);

  const stages = computeBusinessMetrics(database.db, { nowMs: NOW, sinceMs: NOW - HOUR }).visionStages;
  const small = stages["vision_extraction|<=256KB"];
  assert.equal(small.requests, 3);
  assert.deepEqual(small.model, { p50Ms: 2000, p95Ms: 9000, samples: 3 });
  assert.deepEqual(small.total, { p50Ms: 2007, p95Ms: 9007, samples: 3 });
  assert.equal(small.smallSample, true);
  assert.deepEqual(stages["vision_extraction|<=1MB"].model, { p50Ms: 5000, p95Ms: 5000, samples: 1 });
  assert.equal(Object.keys(stages).some((key) => key.startsWith("vision_capture")), false, "摘要损坏的行跳过");
  assert.equal(Object.keys(stages).some((key) => key.startsWith("chat")), false, "只统计识图用途");
});
