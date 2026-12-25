import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";

const DEVICE_ID = "insight-quota-device";

function createRecordingAdminLogStore() {
  const entries = [];
  return {
    maxDetailChars: 20_000,
    entries,
    startAiCall(input) {
      const id = randomUUID();
      entries.push({ id, ...input, status: "pending" });
      return id;
    },
    finishAiCall(id, result) {
      const entry = entries.find((item) => item.id === id);
      if (entry) Object.assign(entry, result);
    },
    list() {
      return entries;
    },
    get(id) {
      return entries.find((entry) => entry.id === id) ?? null;
    },
    cleanup() {},
  };
}

function createTestApp(adminLogStore) {
  const provider = {
    async complete() {
      return {
        choices: [{
          message: { content: '{"title":"测试洞察","summary":"测试","cards":[{"id":"c1","type":"overview","title":"概览","body":"本周平稳"}]}' },
          finish_reason: "stop",
        }],
      };
    },
  };

  return createApp({
    database: createDatabase({ dbPath: ":memory:" }),
    auth: { enforceAppAttest: false },
    limits: { chatRequestsPerMinute: 100 },
    holoSessionService: {
      async verify() {
        return { internalDiagnostics: true };
      },
    },
    aiCallLogs: { enabled: true },
    adminLogStore,
    routes: {
      insight: {
        provider: "quota-test",
        model: "quota-test-model",
        temperature: 0,
        maxTokens: 256,
      },
    },
    providerOverrides: [["quota-test", provider]],
  });
}

async function setFreeMode(app) {
  const response = await app.request("/v1/subscription/acceptance", {
    method: "POST",
    headers: {
      authorization: "Bearer internal-test-token",
      "content-type": "application/json",
      "x-holo-device-id": DEVICE_ID,
    },
    body: JSON.stringify({ mode: "free" }),
  });
  assert.equal(response.status, 200);
}

async function generateInsight(app, usageActionId) {
  return app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": DEVICE_ID,
      "x-holo-quota-mode": "credits",
    },
    body: JSON.stringify({
      purpose: "insight",
      stream: false,
      usageActionId,
      messages: [{ role: "user", content: "额度测试" }],
    }),
  });
}

test("insight quota exposes monthly pool and records rejected requests", async () => {
  const adminLogStore = createRecordingAdminLogStore();
  const app = createTestApp(adminLogStore);
  await setFreeMode(app);

  // 免费版 60 积分/月，memoryInsight 每次 2 积分 → 共可调用 30 次
  for (let index = 1; index <= 30; index += 1) {
    assert.equal((await generateInsight(app, `insight-${index}`)).status, 200);
  }

  const blocked = await generateInsight(app, "insight-31");
  assert.equal(blocked.status, 429);
  const error = (await blocked.json()).error;
  assert.equal(error.code, "QUOTA_EXCEEDED");
  assert.equal(error.quotaType, "memoryInsight");
  assert.equal(error.period, "month");
  assert.equal(error.limit, 60);
  assert.equal(error.used, 60);
  assert.equal(error.remaining, 0);

  const rejectedLog = adminLogStore.entries.find((entry) => entry.status === "quota_exceeded");
  assert.ok(rejectedLog, "额度拒绝应写入 AI 管理日志");
  assert.equal(rejectedLog.error.code, "QUOTA_EXCEEDED");
  assert.equal(rejectedLog.response.period, "month");
});
