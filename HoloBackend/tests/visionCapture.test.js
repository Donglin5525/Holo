import assert from "node:assert/strict";
import { test } from "node:test";
import { readFileSync } from "node:fs";

import { createApp } from "../src/app.js";
import { loadConfig } from "../src/config.js";
import { createDatabase } from "../src/db/database.js";
import { createAdminLogStore } from "../src/admin/adminLogStore.js";
import { getPrompt } from "../src/prompts/promptRegistry.js";
import { buildVisionCaptureMessages } from "../src/prompts/serverPromptPolicy.js";
import {
  CAPTURE_SCHEMA_VERSION,
  normalizeCapture,
  resolveCaptureEnabledDomains,
} from "../src/vision/captureContract.js";

const DEVICE_A = "11111111-2222-4333-8444-555555555555";
// 合法 JPEG 魔数前缀（FF D8 FF E0）
const TINY_JPEG_BASE64 = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46]).toString("base64");

test("vision_capture：路由配置与模型红线（deepseek-flash + reasoningEffort=none）", () => {
  const config = loadConfig();
  const route = config.routes.vision_capture;
  assert.ok(route, "vision_capture 必须有路由配置");
  assert.equal(route.model, "deepseek-flash");
  assert.equal(route.reasoningEffort, "none");
  assert.ok(route.maxTokens > 0);
  assert.ok(route.requestLimits?.perMinute > 0 && route.requestLimits?.perDay > 0);

  const prompt = getPrompt("vision_capture");
  assert.ok(prompt?.content, "vision_capture prompt 必须存在");
  assert.ok(prompt.version >= 1);
  assert.ok(prompt.content.includes("schemaVersion"));
  assert.ok(prompt.content.includes("{{todayISODate}}"));

  const built = buildVisionCaptureMessages([
    { type: "text", text: "收尾提醒" },
    { type: "image_url", image_url: { url: "data:image/jpeg;base64,xxx" } },
  ]);
  assert.equal(built.messages.length, 1);
  assert.equal(built.messages[0].role, "user");
  assert.ok(!built.messages[0].content[0].text.includes("{{todayISODate}}"));
});

test("vision_capture：metadata_only 强制清单已登记", () => {
  const source = readFileSync(new URL("../src/admin/adminLogStore.js", import.meta.url), "utf8");
  assert.ok(source.includes("'vision_capture'"), "adminLogStore 必须将 vision_capture 纳入 metadata_only");
});

test("captureContract：纯账单（含外币红线与个人转账）复用账单护栏", () => {
  const { capture: cnyBill, guards: g1 } = normalizeCapture({
    imageType: "payment_screenshot",
    confidence: 0.96,
    billing: {
      paymentStatus: "completed",
      currency: "CNY",
      merchant: "街角手工咖啡",
      paidAt: "2026-11-30",
      paymentChannel: "微信零钱",
      amountOriginalText: "¥38.00",
      transactions: [
        {
          type: "expense",
          amount: 38,
          note: "手工咖啡",
          date: "2026-11-30",
          amountOriginalText: "¥38.00",
          paymentChannel: "微信零钱",
          confidence: { amount: 0.99, direction: 0.99, paymentStatus: 0.98 },
          categoryCandidate: "手工咖啡",
          normalizedCategoryCandidate: "咖啡",
          semanticCategoryHint: "餐饮",
        },
      ],
    },
    tasks: [],
    thought: null,
  });
  assert.deepEqual(g1, []);
  assert.equal(cnyBill.schemaVersion, CAPTURE_SCHEMA_VERSION);
  assert.equal(cnyBill.captureIntent, "bill");
  assert.equal(cnyBill.billing.transactions.length, 1);
  assert.equal(cnyBill.billing.transactions[0].transfer, null);

  // 外币实付强制拒识
  const { capture: usdBill, guards: g2 } = normalizeCapture({
    imageType: "receipt",
    billing: {
      paymentStatus: "completed",
      currency: "CNY",
      amountOriginalText: "$14.47",
      transactions: [{ type: "expense", amount: 102, amountOriginalText: "$14.47" }],
    },
  });
  assert.equal(usdBill.captureIntent, "reject");
  assert.equal(usdBill.imageType, "foreign_currency");
  assert.equal(usdBill.billing.transactions.length, 0);
  assert.ok(g2.some((g) => g.reason === "foreign_currency_forced_reject"));

  // 个人转账放行
  const { capture: transferBill } = normalizeCapture({
    imageType: "personal_transfer",
    confidence: 0.94,
    billing: {
      paymentStatus: "completed",
      currency: "CNY",
      transactions: [
        {
          type: "expense",
          amount: 500,
          amountOriginalText: "¥500.00",
          transfer: { kind: "transfer", counterparty: "张伟", awaitingReceipt: false },
        },
      ],
    },
  }, { allowPersonalTransfer: true });
  assert.equal(transferBill.captureIntent, "bill");
  assert.equal(transferBill.billing.transactions[0].transfer.kind, "transfer");
  assert.equal(transferBill.billing.transactions[0].transfer.counterparty, "张伟");
});

test("captureContract：纯任务（含子任务与非法时段护栏）", () => {
  const { capture, guards } = normalizeCapture({
    imageType: "chat_action",
    confidence: 0.93,
    tasks: [
      {
        title: "周五前提交 Q4 复盘文档",
        notes: "发给产品评审群林经理",
        dueDate: "2026-12-04",
        dueDateOriginalText: "这周五前",
        isAllDay: false,
        plannedStart: "2026-12-04T14:00",
        plannedEnd: "2026-12-04T15:30",
        subtasks: ["整理营收数据图", "附上首页设计稿"],
        sourceQuote: "林经理：周五下班前把 Q4 复盘文档发我",
        confidence: { intent: 0.95, title: 0.96, time: 0.9 },
      },
      {
        title: "跨天非法时段测试",
        dueDate: "2026-12-05",
        plannedStart: "2026-12-05T18:00",
        plannedEnd: "2026-12-06T09:00",
        confidence: { intent: 0.9, title: 0.9, time: 0.7 },
      },
    ],
  });
  assert.equal(capture.captureIntent, "task");
  assert.equal(capture.tasks.length, 2);
  assert.equal(capture.tasks[0].plannedStart, "2026-12-04T14:00");
  assert.equal(capture.tasks[0].subtasks.length, 2);
  // 跨天时段必须被成对清空
  assert.equal(capture.tasks[1].plannedStart, null);
  assert.equal(capture.tasks[1].plannedEnd, null);
  assert.ok(guards.some((g) => g.reason === "invalid_planned_range_cleared"));
});

test("captureContract：纯想法 + 高铁票复合图 + 关闭域过滤", () => {
  const { capture: thoughtCap } = normalizeCapture({
    imageType: "article_clip",
    confidence: 0.95,
    thought: {
      title: "设计的克制",
      content: "好的工具不是把所有按钮摊在桌面上，而是在你伸手的那一秒刚好接住你。",
      sourceHint: "微信读书",
      keepOriginalImage: true,
      confidence: { intent: 0.96, content: 0.95 },
    },
  });
  assert.equal(thoughtCap.captureIntent, "thought");
  assert.equal(thoughtCap.thought.keepOriginalImage, true);

  // 高铁票复合图
  const mixedRaw = {
    imageType: "mixed",
    confidence: 0.93,
    billing: {
      paymentStatus: "completed",
      currency: "CNY",
      merchant: "铁路12306",
      amountOriginalText: "¥553.00",
      paymentChannel: "招商信用卡3088",
      transactions: [
        {
          type: "expense",
          amount: 553,
          note: "高铁 G123 北京南→上海虹桥",
          date: "2026-11-30",
          amountOriginalText: "¥553.00",
          paymentChannel: "招商信用卡3088",
          confidence: { amount: 0.98, direction: 0.98, paymentStatus: 0.97 },
          semanticCategoryHint: "交通",
        },
      ],
    },
    tasks: [
      {
        title: "乘坐 G123 前往上海虹桥",
        dueDate: "2026-12-05",
        dueDateOriginalText: "12月5日 14:30",
        isAllDay: false,
        plannedStart: "2026-12-05T14:30",
        plannedEnd: "2026-12-05T18:48",
        confidence: { intent: 0.95, title: 0.96, time: 0.95 },
      },
    ],
  };
  const { capture: mixedCap } = normalizeCapture(mixedRaw);
  assert.equal(mixedCap.captureIntent, "mixed");
  assert.equal(mixedCap.billing.transactions.length, 1);
  assert.equal(mixedCap.tasks.length, 1);

  // 若用户在配置中心关闭了 bill，只开 task，复合图自动收口为纯 task
  const domains = resolveCaptureEnabledDomains({ enabledDomains: ["task"] });
  assert.deepEqual(domains, ["task"]);
  const { capture: taskOnlyCap, guards: dg } = normalizeCapture(mixedRaw, { enabledDomains: domains });
  assert.equal(taskOnlyCap.captureIntent, "task");
  assert.equal(taskOnlyCap.billing.transactions.length, 0);
  assert.equal(taskOnlyCap.tasks.length, 1);
  assert.ok(dg.some((g) => g.field === "billing" && g.reason === "domain_disabled_cleared"));
});

test("POST /v1/ai/vision/capture：端到端路由返回正确形状，且敏感正文不进 adminLogStore", async () => {
  const db = createDatabase({ dbPath: ":memory:" });
  const adminLogStore = createAdminLogStore(db);
  const SECRET_NOTE = "SECRET_CHAT_TEXT_NEVER_LOG";
  const stubProvider = {
    async complete() {
      return {
        choices: [{
          message: {
            content: JSON.stringify({
              schemaVersion: 5,
              captureIntent: "task",
              imageType: "chat_action",
              confidence: 0.94,
              tasks: [
                {
                  title: "给客户寄送样品册",
                  notes: SECRET_NOTE,
                  dueDate: "2026-12-03",
                  subtasks: ["确认地址"],
                  confidence: { intent: 0.95, title: 0.95, time: 0.9 },
                },
              ],
            }),
          },
        }],
        usage: { prompt_tokens: 200, completion_tokens: 60 },
      };
    },
  };

  const app = createApp({
    database: db,
    adminLogStore,
    auth: { enforceAppAttest: false },
    routes: {
      vision_capture: {
        provider: "stub",
        model: "deepseek-flash",
        temperature: 0,
        maxTokens: 4000,
        reasoningEffort: "none",
        requestLimits: { perMinute: 100, perDay: 1000 },
      },
    },
    providerOverrides: [["stub", stubProvider]],
    captureAiCallLogs: true,
  });

  const res = await app.request("/v1/ai/vision/capture", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-Holo-Device-Id": DEVICE_A,
    },
    body: JSON.stringify({
      image: TINY_JPEG_BASE64,
      text: SECRET_NOTE,
      capabilities: ["personal_transfer"],
      enabledDomains: ["bill", "task", "thought"],
    }),
  });

  assert.equal(res.status, 200);
  const body = await res.json();
  assert.equal(body.ok, true);
  assert.equal(body.capture.schemaVersion, 5);
  assert.equal(body.capture.captureIntent, "task");
  assert.equal(body.capture.tasks[0].title, "给客户寄送样品册");
  assert.ok(typeof body.automationPolicy?.autoCommitAllowed === "boolean");

  // 隐私哨兵：无论日志或数据库都绝不能出现用户附言或任务内容
  const logs = adminLogStore.list().filter((item) => item.purpose === "vision_capture");
  assert.equal(logs.length, 1);
  const fullEntry = adminLogStore.get(logs[0].id);
  const serialized = JSON.stringify(fullEntry);
  assert.ok(!serialized.includes(SECRET_NOTE), "metadata_only 绝不能泄露任何附言或任务内容");
  assert.equal(fullEntry.response.captureIntent, "task");
  assert.equal(fullEntry.response.taskCount, 1);
  const dbRows = db.db.prepare("SELECT * FROM ai_call_logs WHERE purpose = 'vision_capture'").all();
  assert.equal(dbRows.length, 1);
  assert.ok(!JSON.stringify(dbRows[0]).includes(SECRET_NOTE), "SQLite 日志绝不能落用户附言或正文");
});
