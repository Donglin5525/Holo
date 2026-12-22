// E · 5.2 想法洞察 499（2026-12-21 后端深度排查与执行包）
//
// 线上 /v1/thoughts/insight 有 7 次 499、1 次成功。此前六个想法服务都把「客户端断开信号」和
// 「服务端业务截止信号」合并成一个 clientSignal 传给供应商：截止一到，适配器只能判成
// 「客户端断开」（CLIENT_ABORTED / HTTP 499），线上因此分不清「用户退出页面」和「服务端到点停了」。
// 修复后：clientSignal 只放真正的客户端断开；截止走适配器自己的 timeoutMs（UPSTREAM_TIMEOUT / 504）。
// 这里用真实适配器 + 桩 fetch 验证两种来源各自的归类，以及重放缓存路径的同一口径。
import assert from "node:assert/strict";
import { test } from "node:test";

import { GatewayError } from "../src/errors.js";
import { createOpenAICompatibleProvider } from "../src/providers/openAICompatibleProvider.js";
import { createThoughtInsightService } from "../src/thoughts/thoughtInsightService.js";
import { createThoughtCategoryBriefService } from "../src/thoughts/categoryBriefService.js";
import { createThoughtSemanticRelateService } from "../src/thoughts/semanticRelateService.js";
import { createThoughtOrganizeService } from "../src/thoughts/organizeService.js";
import { createCompletionReplayCache } from "../src/usage/completionReplayCache.js";
import { toThoughtDeadlineExceeded, publicMessage } from "../src/errors.js";

const hangUntilAbort = () => async (_url, init) => new Promise((_, reject) => {
  init.signal.addEventListener("abort", () => reject(Object.assign(new Error("aborted"), { name: "AbortError" })), { once: true });
});

async function withFetch(stub, run) {
  const original = globalThis.fetch;
  globalThis.fetch = stub;
  try {
    return await run();
  } finally {
    globalThis.fetch = original;
  }
}

const baseModule = (deadlineMs, pricing = { inputPerMillionCNY: 3, outputPerMillionCNY: 9, moderationPerCallCNY: 0 }) => ({
  enabled: true, privacyVerified: true, deadlineMs,
  budgets: { perSubjectDailyCNY: 0, ...pricing }, pricing: { inputPerMillionCNY: 3, outputPerMillionCNY: 9 },
  requestLimits: { perMinute: 0, perDay: 0 },
});

const insightConfig = (deadlineMs) => ({
  aiCallLogs: { enabled: false },
  thoughtInsight: baseModule(deadlineMs),
  routes: { thought_insight_v1: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 512 } },
});
const briefConfig = (deadlineMs) => ({
  aiCallLogs: { enabled: false },
  thoughtSemanticRelate: { ...baseModule(deadlineMs), budgets: { perSubjectDailyCNY: 0, moderationPerCallCNY: 0 } },
  routes: { thought_category_brief_v1: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 512 } },
});
const relateConfig = (deadlineMs) => ({
  ...briefConfig(deadlineMs),
  routes: { thought_semantic_relate_v1: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 1400 } },
});
const organizeConfig = (deadlineMs) => ({
  aiCallLogs: { enabled: false },
  thoughtOrganize: { ...baseModule(deadlineMs), budgets: { perTaskMaxCNY: 0, perSubjectDailyCNY: 0, moderationPerCallCNY: 0 } },
  routes: {
    thought_organize_a: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 512 },
    thought_organize_r: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 512 },
    thought_organize_b: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 512 },
  },
});

const adapter = () => createOpenAICompatibleProvider({ baseURL: "https://stub.invalid/v1", apiKey: "k" });
const providers = () => new Map([["stub", adapter()]]);
const budget = () => ({ beginOperation: () => ({ allowed: true, handle: { subjectId: "s", operationId: "o", dayKey: "d", attempts: 1 } }), reserveMore: () => ({ ok: true }), settleOperation: () => ({ ok: true }), dailySnapshot: () => ({ committedMicro: 0, reservedMicro: 0 }) });

const insightArgs = { deviceId: "d", subjectId: "s", body: { schemaVersion: 1, operationId: "op-insight-1", textRevision: "rev-1", text: "合成想法正文" } };
const briefBody = {
  schemaVersion: 1, operationId: "op-brief-0001", engineVersion: "e", topic: { title: "跑步" },
  members: [{ ref: "m1", text: "今天跑步五公里。", source: "user" }, { ref: "m2", text: "配速快了。", source: "user" }, { ref: "m3", text: "休息日。", source: "ai" }],
};
const relateBody = {
  schemaVersion: 1, operationId: "op-relate-001", textRevision: "r", engineVersion: "v",
  target: { ref: "T0", text: "今天跑步五公里。" }, candidates: [{ ref: "P0", title: "跑步", representatives: [{ ref: "R0", text: "配速逐渐稳定。" }] }],
};
const organizeBody = {
  schemaVersion: 2, operationId: "op-organize-01", textRevision: "r-1", catalogRevision: "c-1", text: "今天跑步五公里。",
  catalog: [], blockedRefs: [], blockedNames: [],
};

const capture = (promise) => promise.then(() => ({ ok: true }), (error) => ({ ok: false, error }));

test("洞察：服务端业务截止 → 408 THOUGHT_DEADLINE_EXCEEDED（不再误记为 499，也不是会触发老客户端自动重试的 5xx）", async () => {
  const service = createThoughtInsightService({ config: insightConfig(30), providers: providers(), adminLogStore: null, budgetStore: budget(), contentModeration: null });
  const { ok, error } = await withFetch(hangUntilAbort(), () => capture(service.insight({ ...insightArgs, clientSignal: null })));
  assert.equal(ok, false);
  // 这三个接口（洞察 / 主题摘要 / 脉络核对）的 iOS 客户端默认对 5xx 自动重试：截止本来就是因为慢，
  // 重试只会每次再撞截止、每次都是新的付费调用 → 用 4xx 表达，不触发重试
  assert.equal(error.code, "THOUGHT_DEADLINE_EXCEEDED");
  assert.equal(error.status, 408);
  assert.equal(error.details.reason, "deadline");
  assert.equal(publicMessage(error.code), "这次生成用时过长，请稍后重试");
});

test("截止转换只动截止类错误：其余错误（含客户端取消、输出无效）原样透出", () => {
  const passthrough = [
    new GatewayError("CLIENT_ABORTED", "x", 499),
    new GatewayError("MODEL_OUTPUT_INVALID", "x", 502),
    new GatewayError("UPSTREAM_SSE_INCOMPLETE", "x", 502),
    new GatewayError("MODEL_UNAVAILABLE", "x", 503),
  ];
  for (const error of passthrough) assert.equal(toThoughtDeadlineExceeded(error), error);
  const timeout = Object.assign(new GatewayError("UPSTREAM_TIMEOUT", "x", 504), { failureClass: "timeout", outcomeUnknown: true });
  const mapped = toThoughtDeadlineExceeded(timeout);
  assert.equal(mapped.code, "THOUGHT_DEADLINE_EXCEEDED");
  assert.equal(mapped.status, 408);
  assert.equal(toThoughtDeadlineExceeded(null), null);
});

test("洞察：客户端真正断开 → CLIENT_ABORTED / 499（保持原口径）", async () => {
  const service = createThoughtInsightService({ config: insightConfig(30_000), providers: providers(), adminLogStore: null, budgetStore: budget(), contentModeration: null });
  const controller = new AbortController();
  const { ok, error } = await withFetch(hangUntilAbort(), async () => {
    const pending = capture(service.insight({ ...insightArgs, clientSignal: controller.signal }));
    await new Promise((resolve) => setImmediate(resolve));
    controller.abort();
    return pending;
  });
  assert.equal(ok, false);
  assert.equal(error.code, "CLIENT_ABORTED");
  assert.equal(error.status, 499);
  assert.equal(error.failureClass, "client_abort");
});

test("洞察：截止与断开相撞（截止先到）→ 仍归服务端截止（408）", async () => {
  const service = createThoughtInsightService({ config: insightConfig(20), providers: providers(), adminLogStore: null, budgetStore: budget(), contentModeration: null });
  const controller = new AbortController();
  setTimeout(() => controller.abort(), 40);
  const { error } = await withFetch(hangUntilAbort(), () => capture(service.insight({ ...insightArgs, clientSignal: controller.signal })));
  assert.equal(error.code, "THOUGHT_DEADLINE_EXCEEDED");
  assert.equal(error.status, 408);
});

test("类别简报（接入重放缓存）：截止 → UPSTREAM_TIMEOUT；客户端断开不传到上游、不产生任何 499", async () => {
  const cache = createCompletionReplayCache({ ttlMs: 60_000, maxEntries: 10 });
  const seen = [];
  const service = createThoughtCategoryBriefService({
    config: briefConfig(20), providers: new Map([["stub", { async complete(request) {
      seen.push(request);
      return adapter().complete(request);
    } }]]),
    adminLogStore: null, budgetStore: budget(), contentModeration: null, completionReplayCache: cache,
  });
  const controller = new AbortController();
  // 客户端在请求进行中断开：上游请求不应带客户端信号
  const { error } = await withFetch(hangUntilAbort(), async () => {
    const pending = capture(service.brief({ deviceId: "d", subjectId: "s", body: briefBody, clientSignal: controller.signal }));
    await new Promise((resolve) => setImmediate(resolve));
    controller.abort();
    return pending;
  });
  assert.equal(seen.length, 1);
  assert.equal(seen[0].clientSignal, undefined, "重放路径：客户端断开不传到上游");
  assert.ok(seen[0].timeoutMs > 0 && seen[0].timeoutMs <= 20, `服务端截止以 timeoutMs 下传：${seen[0].timeoutMs}`);
  assert.equal(error.code, "UPSTREAM_TIMEOUT", "到点是服务端截止，不是客户端取消");
  assert.equal(error.status, 504);
});

test("语义关联（未接重放缓存）：客户端断开 → 499；截止 → 504", async () => {
  const service = createThoughtSemanticRelateService({ config: relateConfig(20), providers: providers(), adminLogStore: null, budgetStore: budget(), contentModeration: null });
  const deadline = await withFetch(hangUntilAbort(), () => capture(service.relate({ deviceId: "d", subjectId: "s", body: relateBody, clientSignal: null })));
  assert.equal(deadline.error.code, "UPSTREAM_TIMEOUT");
  assert.equal(deadline.error.status, 504);
  const slow = createThoughtSemanticRelateService({ config: relateConfig(30_000), providers: providers(), adminLogStore: null, budgetStore: budget(), contentModeration: null });
  const controller = new AbortController();
  const aborted = await withFetch(hangUntilAbort(), async () => {
    const pending = capture(slow.relate({ deviceId: "d", subjectId: "s", body: { ...relateBody, operationId: "op-relate-002" }, clientSignal: controller.signal }));
    await new Promise((resolve) => setImmediate(resolve));
    controller.abort();
    return pending;
  });
  assert.equal(aborted.error.code, "CLIENT_ABORTED");
  assert.equal(aborted.error.status, 499);
});

test("整理：业务截止 → UPSTREAM_TIMEOUT / 504；适配器层日志口径同样是超时", async () => {
  const service = createThoughtOrganizeService({ config: organizeConfig(20), providers: providers(), adminLogStore: null, budgetStore: budget(), contentModeration: null });
  const { error } = await withFetch(hangUntilAbort(), () => capture(service.organize({ deviceId: "d", subjectId: "s", body: organizeBody, clientSignal: null })));
  assert.equal(error.code, "UPSTREAM_TIMEOUT");
  assert.equal(error.status, 504);
});

test("正常成功路径不受影响：截止时间以 timeoutMs 传给适配器，不进上游请求体", async () => {
  const bodies = [];
  const okFetch = async (_url, init) => {
    bodies.push(JSON.parse(init.body));
    return { ok: true, status: 200, json: async () => ({ choices: [{ index: 0, message: { role: "assistant", content: JSON.stringify({
      schemaVersion: 1, operationId: "op-insight-1", textRevision: "rev-1",
      observations: [{ id: "o1", quote: "合成想法正文", rangeUTF16: [0, 6], perspective: "换个角度看", nextStep: "写下来" }],
      perspectives: [], nextStep: null,
    }) }, finish_reason: "stop" }], usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 } }) };
  };
  const service = createThoughtInsightService({ config: insightConfig(30_000), providers: providers(), adminLogStore: null, budgetStore: budget(), contentModeration: null });
  await withFetch(okFetch, () => service.insight({ ...insightArgs, clientSignal: null }).catch((error) => error));
  assert.equal(bodies.length, 1);
  assert.equal(Object.hasOwn(bodies[0], "timeoutMs"), false);
  assert.equal(Object.hasOwn(bodies[0], "clientSignal"), false);
});
