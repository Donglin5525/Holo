import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";

const DEVICE_ID = "unified-credits-device";
const JPEG_BASE64 = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10]).toString("base64");
const INTERNAL_HEADERS = {
  authorization: "Bearer internal-test-token",
  "content-type": "application/json",
  "x-holo-device-id": DEVICE_ID,
};

function createCreditsApp({ visionContent, failVision = false, ...appOverrides } = {}) {
  const database = createDatabase({ dbPath: ":memory:" });
  const provider = {
    async complete({ purpose }) {
      if (purpose === "vision_capture" || purpose === "vision_extraction") {
        if (failVision) throw new Error("simulated vision error");
        return {
          choices: [{
            message: {
              content: visionContent ?? JSON.stringify({
                schemaVersion: 5,
                captureIntent: "bill",
                imageType: "receipt",
                confidence: "high",
                rejectReason: null,
                billing: {
                  paymentStatus: "succeeded",
                  currency: "CNY",
                  merchant: "测试商户",
                  paidAt: "2026-12-07T12:00:00+08:00",
                  paymentChannel: "微信支付",
                  transactions: [{ amount: 38, isIncome: false, note: "测试消费" }],
                },
                tasks: [],
                thought: null,
              }),
            },
            finish_reason: "stop",
          }],
        };
      }
      return {
        choices: [{ message: { content: "ok" }, finish_reason: "stop" }],
      };
    },
  };

  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    holoSessionService: {
      async verify() {
        return { internalDiagnostics: true };
      },
    },
    routes: {
      chat: { provider: "test-ai", model: "test-model", temperature: 0, maxTokens: 128 },
      agent_loop: { provider: "test-ai", model: "test-model", temperature: 0, maxTokens: 128 },
      finance_action_parser: { provider: "test-ai", model: "test-model", temperature: 0, maxTokens: 128 },
      vision_capture: { provider: "test-ai", model: "test-vision", temperature: 0, maxTokens: 512 },
      vision_extraction: { provider: "test-ai", model: "test-vision", temperature: 0, maxTokens: 512 },
    },
    providerOverrides: [["test-ai", provider]],
    ...appOverrides,
  });

  return { app };
}

async function setTier(app, mode, quotaMode = "credits") {
  const res = await app.request("/v1/subscription/acceptance", {
    method: "POST",
    headers: {
      ...INTERNAL_HEADERS,
      ...(quotaMode ? { "x-holo-quota-mode": quotaMode } : {}),
    },
    body: JSON.stringify({ mode }),
  });
  assert.equal(res.status, 200);
  return res.json();
}

async function getCreditsStatus(app, quotaMode = "credits") {
  const res = await app.request("/v1/subscription/status", {
    headers: {
      "x-holo-device-id": DEVICE_ID,
      ...(quotaMode ? { "x-holo-quota-mode": quotaMode } : {}),
    },
  });
  assert.equal(res.status, 200);
  return (await res.json()).quotas;
}

async function postVisionCapture(app, usageActionId, quotaMode = "credits") {
  return app.request("/v1/ai/vision/capture", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": DEVICE_ID,
      ...(quotaMode ? { "x-holo-quota-mode": quotaMode } : {}),
    },
    body: JSON.stringify({ image: JPEG_BASE64, enabledDomains: ["bill", "task", "thought"], usageActionId }),
  });
}

async function postChat(app, purpose, usageActionId, quotaMode = "credits") {
  return app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": DEVICE_ID,
      ...(quotaMode ? { "x-holo-quota-mode": quotaMode } : {}),
    },
    body: JSON.stringify({
      purpose,
      stream: false,
      usageActionId,
      messages: [{ role: "user", content: "测试" }],
    }),
  });
}

test("跨功能共用 60 积分月池：深度洞察 40 + 6 次截图 18 = 58，第 7 次截图撞墙但 1 分记账仍可通过", async () => {
  const { app } = createCreditsApp();
  await setTier(app, "free");

  assert.equal((await postChat(app, "agent_loop", "deep-1")).status, 200);
  for (let i = 1; i <= 6; i += 1) {
    assert.equal((await postVisionCapture(app, `vis-${i}`)).status, 200);
  }

  const midQuotas = await getCreditsStatus(app);
  assert.equal(midQuotas.credits.used, 58);
  assert.equal(midQuotas.credits.remaining, 2);
  assert.equal(midQuotas.vision.remaining, 0);

  // 剩 2 分不够 3 分截图 → 429
  const blockedVision = await postVisionCapture(app, "vis-7");
  assert.equal(blockedVision.status, 429);
  const visionErr = (await blockedVision.json()).error;
  assert.equal(visionErr.code, "QUOTA_EXCEEDED");
  assert.equal(visionErr.quotaType, "vision");
  assert.equal(visionErr.remaining, 2);
  assert.equal(visionErr.upgradeAvailable, true);

  // 但仍可做 2 次 1 分的一句话记账
  assert.equal((await postChat(app, "finance_action_parser", "nl-1")).status, 200);
  assert.equal((await postChat(app, "finance_action_parser", "nl-2")).status, 200);
  assert.equal((await postChat(app, "finance_action_parser", "nl-3")).status, 429);

  const finalQuotas = await getCreditsStatus(app);
  assert.equal(finalQuotas.credits.used, 60);
  assert.equal(finalQuotas.credits.remaining, 0);
});

test("截图识别公平扣分：无关图或上游报错自动释放，0 扣分", async () => {
  const { app: unrelatedApp } = createCreditsApp({
    visionContent: JSON.stringify({
      schemaVersion: 5,
      captureIntent: "none",
      imageType: "unrelated",
      confidence: "high",
      rejectReason: "无关图片",
      billing: { transactions: [] },
      tasks: [],
      thought: null,
    }),
  });
  await setTier(unrelatedApp, "free");
  assert.equal((await postVisionCapture(unrelatedApp, "unrelated-1")).status, 200);
  assert.equal((await getCreditsStatus(unrelatedApp)).credits.used, 0);

  const { app: failingApp } = createCreditsApp({ failVision: true });
  await setTier(failingApp, "free");
  assert.equal((await postVisionCapture(failingApp, "fail-1")).status, 502);
  assert.equal((await getCreditsStatus(failingApp)).credits.used, 0);
});

test("语音按分钟向上取整扣分（每分钟 3 分），Plus 支持 1,000 分月池", async () => {
  const { app } = createCreditsApp();
  await setTier(app, "plus");

  const sendVoice = async (seconds, actionId) => {
    const form = new FormData();
    form.append("audio", new Blob([new Uint8Array([1, 2, 3])], { type: "audio/m4a" }), "voice.m4a");
    form.append("durationSeconds", String(seconds));
    form.append("usageActionId", actionId);
    return app.request("/v1/asr/transcriptions", {
      method: "POST",
      headers: {
        "x-holo-device-id": DEVICE_ID,
        "x-holo-quota-mode": "credits",
      },
      body: form,
    });
  };

  assert.equal((await sendVoice(30, "v-30")).status, 200);
  assert.equal((await getCreditsStatus(app)).credits.used, 3);

  // 125 秒 = 3 分钟 → +9 分（累计 12）
  assert.equal((await sendVoice(125, "v-125")).status, 200);
  assert.equal((await getCreditsStatus(app)).credits.used, 12);

  // 300 秒 = 5 分钟 → +15 分（累计 27）
  assert.equal((await sendVoice(300, "v-300")).status, 200);
  const quotas = await getCreditsStatus(app);
  assert.equal(quotas.credits.limit, 1000);
  assert.equal(quotas.credits.used, 27);
  assert.equal(quotas.credits.remaining, 973);
});

test("老版本客户端兼容性：不带 x-holo-quota-mode 走既有 8 项独立日/周/月池，截图不扣分、双池隔离", async () => {
  const { app } = createCreditsApp();
  await setTier(app, "free", null);

  const legacyQuotas = await getCreditsStatus(app, null);
  assert.deepEqual(Object.keys(legacyQuotas).sort(), [
    "asr",
    "chat",
    "deepAnalysis",
    "lifePlan",
    "memoryInsight",
    "naturalLanguageFinance",
    "naturalLanguageTask",
    "taskSplit",
  ]);
  assert.equal("credits" in legacyQuotas, false);
  assert.equal("vision" in legacyQuotas, false);
  assert.equal(legacyQuotas.chat.limit, 15);
  assert.equal(legacyQuotas.chat.period, "day");
  assert.equal(legacyQuotas.deepAnalysis.limit, 1);
  assert.equal(legacyQuotas.deepAnalysis.period, "day");
  assert.equal(legacyQuotas.memoryInsight.limit, 1);
  assert.equal(legacyQuotas.memoryInsight.period, "week");
  assert.equal(legacyQuotas.taskSplit.limit, 5);
  assert.equal(legacyQuotas.taskSplit.period, "month");
  assert.equal(legacyQuotas.asr.maxSeconds, 60);

  // 老版本截图识别不受积分限制
  for (let i = 1; i <= 3; i += 1) {
    assert.equal((await postVisionCapture(app, `legacy-vis-${i}`, null)).status, 200);
  }

  // 老版本对话只扣 legacy chat 日池，不污染新版 credits 月池
  assert.equal((await postChat(app, "chat", "legacy-chat-1", null)).status, 200);
  const legacyAfter = await getCreditsStatus(app, null);
  assert.equal(legacyAfter.chat.used, 1);
  assert.equal(legacyAfter.chat.remaining, 14);

  const creditsFresh = await getCreditsStatus(app, "credits");
  assert.equal(creditsFresh.credits.used, 0);
  assert.equal(creditsFresh.credits.remaining, 60);
});

test("配置开关 quotaModeDefault='credits' 可在未来无发版全量切换无头请求", async () => {
  const { app } = createCreditsApp({ quotaModeDefault: "credits" });
  const quotas = await getCreditsStatus(app, null);
  assert.equal(quotas.credits.limit, 60);
  assert.equal(quotas.credits.period, "month");
  assert.equal(quotas.vision.limit, 20);
});
