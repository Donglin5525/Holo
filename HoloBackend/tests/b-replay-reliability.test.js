// B · 周期回放交付与重试（2026-12-21 后端深度排查与执行包 02-B）
//
// 锁定：
//   1) 模型按提示词给出 health 卡时，服务端转换成旧版客户端认识的 overview + moduleHint=health，
//      单次可用（此前：invalid_schema → 原样重发 → 再超时 → 173 秒后失败）；
//   2) 首次合法立即交付；只有明确可修的输出问题才修复一次，且修复消息与首次不同、不含模型原文；
//   3) 任务级 90 秒总预算：单次调用时限随剩余时间收紧，超时后不再盲发，没有第 3 次相同请求；
//   4) 成功只扣一次、失败释放一次、取消后不再付费调用。
// 全部走真实执行器 + 真实适配器 + 桩 fetch 与可控时钟，零外网、零真实模型。
import assert from "node:assert/strict";
import { test } from "node:test";
import { randomBytes } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { createDatabase } from "../src/db/database.js";
import { createCloudAnalysisExecutor } from "../src/agent/cloudAnalysisExecutor.js";
import { createCloudAnalysisTaskStore } from "../src/agent/cloudAnalysisTaskStore.js";
import { createQuotaActionLedgerStore } from "../src/usage/quotaActionLedgerStore.js";

import {
  VALID_INSIGHT, VALID_DIGEST, makeHarness, makeVendor, adapter, completion, okCompletion, httpResponse, withUpstream,
  createReplayTask, createDigestTask, makeClock, makeQuotaLedger, QWEN_INSIGHT,
} from "./fixtures/cloudTaskTestKit.js";

const harness = (extras = {}, startMs) => {
  const events = [];
  const h = makeHarness({
    vendors: { deepseek: adapter("deepseek"), qwen: adapter("qwen") },
    startMs,
    extras: { insightRoute: QWEN_INSIGHT, businessEvents: { record: (event) => events.push(event) }, ...extras },
  });
  return { ...h, events };
};

// health.dataAvailability 的真实形态 = iOS JSONEncoder 输出的对象（黄金样本由
// HoloTests/Services/AI/HealthInsightContextBuilderTests.swift 用真实编码器证明），不是裸字符串。
const healthOf = (dataAvailability, extra = {}) => ({
  periodType: "weekly",
  // 与 Swift 默认值一致的完整形状；未给出的富字段由编码器补默认值，这里只放关键项
  health: { sleepDurationHours: null, stepCount: null, standHours: null, workoutMinutes: null,
    dataAvailability, signals: [], ...extra },
});
const HEALTH_CONTEXT = JSON.stringify(healthOf({ kind: "fullyAvailable" }, { sleepDurationHours: 7.2, stepCount: 6000 }));
const HEALTH_PARTIAL_CONTEXT = JSON.stringify(healthOf(
  { kind: "partiallyAvailable", availableTypes: ["sleep"], missingTypes: ["workout"] }, { sleepDurationHours: 7.2 }));
// 未授权（iOS 在未授权时仍会生成 notAvailable 对象）
const NOT_AVAILABLE_CONTEXT = JSON.stringify(healthOf({ kind: "notAvailable", reason: "未授权" }));
const HEALTH_EMPTY_OBJECT_CONTEXT = JSON.stringify(healthOf({}, {}));
const NO_HEALTH_CONTEXT = JSON.stringify({ periodType: "weekly", summary: "合成周期素材" });

/** 已发版客户端 MemoryInsightCardType 的 8 类卡型 */
const LEGACY_CARD_TYPES = new Set(["habit", "finance", "task", "thought", "milestone", "cross_domain", "overview", "anomaly"]);
const overviewCard = (id, extra = {}) => ({ id, type: "overview", title: `概览${id}`, body: "本周整体平稳。", evidence: [], ...extra });
const healthCard = (extra = {}) => ({
  id: "h1", type: "health", title: "本期健康盘点", body: "本期日均睡眠 7.2 小时，比上期多 0.4 小时。",
  evidence: [{ id: "e1", label: "本期日均睡眠 7.2 小时", date: null, sourceType: "healthSummary" }],
  suggestedQuestion: "睡眠怎么改善？",
  ...extra,
});
const insight = (cards, extra = {}) => JSON.stringify({
  title: "平稳的一周", summary: "这一周节奏平稳。", cards, suggestedQuestions: [], ...extra,
});

/** 挂起直到适配器中止（模拟上游一直不回） */
const hangUntilAbort = (onHang = () => {}) => ({ init }) => new Promise((_, reject) => {
  onHang();
  init.signal.addEventListener("abort", () => reject(Object.assign(new Error("aborted"), { name: "AbortError" })), { once: true });
});

const names = (events, name) => events.filter((event) => event.name === name);

// ────────────────────────── B1 健康卡兼容 ──────────────────────────

/** 用「伪供应商客户端」的 harness：直接按应答序列返回，用于健康卡规范化与准入边界 */
function vendorHarness(responses, extras = {}) {
  const events = [];
  const vendor = makeVendor("qwen", responses);
  const h = makeHarness({
    vendors: { deepseek: makeVendor("deepseek"), qwen: vendor },
    extras: { insightRoute: QWEN_INSIGHT, businessEvents: { record: (event) => events.push(event) }, ...extras },
  });
  return { ...h, events, vendor };
}

const savedOutput = (h, taskId) => {
  const result = h.store.getDecrypted(taskId, ["result"]).result;
  return JSON.parse((typeof result === "string" ? JSON.parse(result) : result).output);
};

test("B1 健康单卡：首次即通过、单次调用、交付的是 overview+moduleHint=health", async () => {
  const h = vendorHarness([insight([healthCard()])]);
  const task = createReplayTask(h.store, { snapshot: HEALTH_CONTEXT });
  assert.equal(await h.executor.run(task.id), "completed");
  assert.equal(h.vendor.calls.length, 1, "健康卡不得触发重试");
  const saved = savedOutput(h, task.id);
  assert.equal(saved.cards.length, 1);
  assert.deepEqual(
    { type: saved.cards[0].type, moduleHint: saved.cards[0].moduleHint, id: saved.cards[0].id, title: saved.cards[0].title },
    { type: "overview", moduleHint: "health", id: "h1", title: "本期健康盘点" },
  );
  assert.deepEqual(saved.cards[0].evidence, healthCard().evidence, "健康证据原样保留");
  assert.equal(saved.cards[0].suggestedQuestion, "睡眠怎么改善？");
  assert.equal(Object.hasOwn(saved.cards[0], "memoryCandidate"), false, "健康卡不带记忆候选（不扩大健康记忆准入）");
  assert.ok(LEGACY_CARD_TYPES.has(saved.cards[0].type), "交付卡型必须在旧版 8 类白名单内");
  assert.equal(h.quota.calls.commit, 1);
  assert.equal(h.quota.calls.release, 0);
});

test("B1 健康卡与普通概览混合：两张 overview 并存、各自归属正确、原概览不被覆盖", async () => {
  const h = vendorHarness([insight([overviewCard("o1"), healthCard({ memoryCandidate: {
    subjectKey: "sleep", semanticType: "stablePattern", displaySummary: "睡得稳", aiUseSummary: "x",
  } }), overviewCard("o2", { moduleHint: "finance" })])]);
  const task = createReplayTask(h.store, { snapshot: HEALTH_CONTEXT });
  assert.equal(await h.executor.run(task.id), "completed");
  assert.equal(h.vendor.calls.length, 1);
  const saved = savedOutput(h, task.id);
  assert.deepEqual(saved.cards.map((card) => [card.id, card.moduleHint]), [["o1", undefined], ["h1", "health"], ["o2", "finance"]]);
  assert.equal(saved.cards[0].title, "概览o1");
  assert.equal(Object.hasOwn(saved.cards[1], "memoryCandidate"), false, "健康卡的记忆候选不随转换进入旧版客户端");
});

test("B1 无健康数据（health.dataAvailability=notAvailable）：模型仍给健康卡 → 按编造拒绝，修复后无健康卡才交付", async () => {
  const h = vendorHarness([insight([healthCard()]), insight([overviewCard("o1")])]);
  const task = createReplayTask(h.store, { snapshot: NOT_AVAILABLE_CONTEXT });
  assert.equal(await h.executor.run(task.id), "completed");
  assert.equal(h.vendor.calls.length, 2);
  const rejected = names(h.events, "rejected");
  assert.equal(rejected.length, 1);
  assert.equal(rejected[0].reason, "invalid_schema.health_without_context");
  assert.match(h.vendor.calls[1].messages.at(-1).content, /没有可用的健康数据/);
  assert.deepEqual(savedOutput(h, task.id).cards.map((card) => card.id), ["o1"], "编造的健康卡不得进入业务数据");
});

test("B1 无健康素材（旧版上下文没有 health 字段）：旧版输出原样通过，单次调用", async () => {
  const h = vendorHarness([insight([overviewCard("o1")])]);
  const task = createReplayTask(h.store, { snapshot: NO_HEALTH_CONTEXT });
  assert.equal(await h.executor.run(task.id), "completed");
  assert.equal(h.vendor.calls.length, 1);
  assert.deepEqual(savedOutput(h, task.id).cards.map((card) => card.type), ["overview"]);
});

test("B1 有健康权限与数据时记忆准入不变：健康卡即使带 memoryCandidate 也不进入长期记忆候选", async () => {
  // 与 iOS MemoryCandidateSemanticMapper 同口径：overview 不在可晋升类型内
  const h = vendorHarness([insight([healthCard({ memoryCandidate: {
    subjectKey: "sleep", semanticType: "stablePattern", displaySummary: "睡得稳", aiUseSummary: "x",
  } })])]);
  const task = createReplayTask(h.store, { snapshot: HEALTH_CONTEXT });
  await h.executor.run(task.id);
  assert.equal(Object.hasOwn(savedOutput(h, task.id).cards[0], "memoryCandidate"), false);
});

test("B1 health 卡带冲突的 moduleHint → 单列拒绝原因；未知卡型仍拒绝；伪造 matchedSourceId 仍拒绝", async () => {
  const { checkInsightOutput, insightRepairInstruction } = await import("../src/agent/insightOutputValidator.js");
  const conflict = checkInsightOutput(insight([healthCard({ moduleHint: "finance" })]));
  assert.deepEqual(conflict, { ok: false, reason: "invalid_schema", detail: "health_hint_conflict" });
  assert.match(insightRepairInstruction(conflict), /health/);
  const unknown = checkInsightOutput(insight([{ id: "x", type: "mood", title: "t", body: "b" }]));
  assert.deepEqual(unknown, { ok: false, reason: "invalid_schema", detail: "card_type" });
  const forged = checkInsightOutput(insight([overviewCard("o1", { evidence: [{ id: "e", label: "l", matchedSourceId: "abc" }] })]));
  assert.deepEqual(forged, { ok: false, reason: "invalid_schema", detail: "card_evidence" });
  // health 卡带 moduleHint=health（已合规）→ 直接转换
  const ok = checkInsightOutput(insight([healthCard({ moduleHint: "health" })]));
  assert.equal(ok.ok, true);
  assert.equal(JSON.parse(ok.output).cards[0].type, "overview");
});

// ────────────────────────── B2 修复与总预算 ──────────────────────────

/** 建一个走真实适配器的回放执行器（harness 自带） */
function replayHarness(startMs, extras = {}) {
  return harness(extras, startMs);
}

test("B2 首次合法结果：1 次调用、validated 1 次、提交 1 次、推送 1 次", async () => {
  const h = replayHarness();
  const task = createReplayTask(h.store);
  await withUpstream({ qwen: [okCompletion(VALID_INSIGHT)] }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "completed");
    assert.equal(requests.qwen.length, 1);
  });
  assert.equal(names(h.events, "validated").length, 1);
  assert.equal(names(h.events, "rejected").length, 0);
  assert.equal(h.quota.calls.commit, 1);
  assert.equal(h.quota.calls.release, 0);
  assert.equal(h.pushes.length, 1);
});

test("B2 首次坏 JSON 后单次修复成功：2 次调用、修复消息与首次不同且带结构要求、不回填模型原文", async () => {
  const h = replayHarness();
  const task = createReplayTask(h.store);
  const badOutput = "这不是 JSON：SYNTH-MODEL-RAW-SENTINEL";
  await withUpstream({ qwen: [okCompletion(badOutput), okCompletion(VALID_INSIGHT)] }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "completed");
    assert.equal(requests.qwen.length, 2);
    const first = requests.qwen[0].body.messages;
    const second = requests.qwen[1].body.messages;
    assert.notDeepEqual(first, second, "不得原样重发");
    assert.deepEqual(second.slice(0, first.length), first, "修复请求保留原始素材");
    assert.equal(second.length, first.length + 1);
    assert.equal(second[second.length - 1].role, "user");
    const repair = second[second.length - 1].content;
    assert.match(repair, /JSON/);
    assert.equal(repair.includes("SYNTH-MODEL-RAW-SENTINEL"), false, "修复消息不得携带模型原文");
    assert.equal(requests.qwen[1].body.messages.at(-1).content.includes("SYNTH"), false);
  });
  assert.deepEqual(names(h.events, "rejected").map((event) => event.reason), ["invalid_json"]);
  assert.equal(names(h.events, "validated").length, 1);
  assert.equal(h.quota.calls.commit, 1);
});

test("B2 首次字段组错误（未知卡型）：修复消息给出白名单原因；修复后仍错 → 失败并释放，不出现第 3 次", async () => {
  const h = replayHarness();
  const task = createReplayTask(h.store);
  const badType = insight([{ id: "c1", type: "mood", title: "情绪", body: "正文" }]);
  await withUpstream({ qwen: [okCompletion(badType), okCompletion(badType)] }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "failed");
    assert.equal(requests.qwen.length, 2, "修复一次为上限");
    assert.match(requests.qwen[1].body.messages.at(-1).content, /habit \/ finance/);
    assert.match(requests.qwen[1].body.messages.at(-1).content, /moduleHint/);
  });
  assert.deepEqual(names(h.events, "rejected").map((event) => event.reason), ["invalid_schema.card_type", "invalid_schema.card_type"]);
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.quota.calls.release, 1);
});

test("B2 首次超时：1 次调用即失败（结果未知不盲发）、不等待、释放额度", async () => {
  const h = replayHarness(undefined, { insightRoute: { ...QWEN_INSIGHT, timeoutMs: 20 } });
  const task = createReplayTask(h.store);
  await withUpstream({ qwen: [hangUntilAbort()] }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "failed");
    assert.equal(requests.qwen.length, 1, "超时后不得重发");
  });
  assert.deepEqual(h.clock.waits, []);
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.pushes.length, 0);
});

test("B2 线上场景（带路由时限）：首轮 52 秒坏 JSON、修复轮用剩余预算收紧的单次时限后超时 → 失败且仅 2 次", async () => {
  const start = Date.UTC(2026, 11, 21, 1, 28);
  const h = replayHarness(start, { insightRoute: { ...QWEN_INSIGHT, timeoutMs: 30 } });
  const task = createReplayTask(h.store);
  await withUpstream({
    qwen: [
      () => { h.clock.advance(52_580); return okCompletion("这不是 JSON"); },
      hangUntilAbort(() => h.clock.advance(30_000)),
    ],
  }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "failed");
    assert.equal(requests.qwen.length, 2, "修复轮超时后不得再发");
  });
  assert.deepEqual(h.clock.waits, [], "修复轮超时后不再退避等待");
  const total = h.clock.now() - start;
  assert.ok(total <= 90_000, `总耗时 ${total}ms 不得超过 90 秒预算`);
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.pushes.length, 0);
});

test("B2 剩余不足 15 秒不再修复：首轮 80 秒后返回坏 JSON → 不发修复、直接失败释放", async () => {
  const h = replayHarness();
  const task = createReplayTask(h.store);
  await withUpstream({ qwen: [() => { h.clock.advance(80_000); return okCompletion("坏输出"); }] }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "failed");
    assert.equal(requests.qwen.length, 1, "剩余不足不得再付费调用");
  });
  assert.equal(h.quota.calls.release, 1);
});

test("B2 单次调用时限随剩余时间收紧：执行器把剩余预算作为 timeoutMs 真实下传给适配器", async () => {
  const h = vendorHarness([
    () => { h.clock.advance(50_000); return completion("坏输出"); },
    () => { h.clock.advance(31_500); return completion("还是坏输出"); },
  ]);
  const task = createReplayTask(h.store);
  assert.equal(await h.executor.run(task.id), "failed");
  assert.equal(h.vendor.calls.length, 2);
  assert.equal(h.vendor.calls[0].timeoutMs, 90_000 - 8_000, "首次调用 = 总预算 − 收尾预留");
  assert.equal(h.vendor.calls[1].timeoutMs, 90_000 - 50_000 - 8_000, "修复调用按剩余时间收紧");
  // 第二轮又用掉 31.5 秒后剩余 0.5 秒：即使还有输出问题也不得再发
  assert.equal(names(h.events, "rejected").length, 2);
  assert.equal(h.quota.calls.release, 1);
});

test("B2 路由自带更紧时限：取路由时限与剩余时间的较小值", async () => {
  const h = vendorHarness([VALID_INSIGHT], { insightRoute: { ...QWEN_INSIGHT, timeoutMs: 30_000 } });
  const task = createReplayTask(h.store);
  await h.executor.run(task.id);
  assert.equal(h.vendor.calls[0].timeoutMs, 30_000, "路由 30 秒 < 剩余 82 秒 → 用路由时限");
});

test("B2 总预算不外溢到其他云任务类型：摘要归纳不带任务级 deadline", async () => {
  const h = vendorHarness([VALID_DIGEST], { insightRoute: { ...QWEN_INSIGHT, timeoutMs: 30_000 } });
  const task = createDigestTask(h.store);
  await h.executor.run(task.id);
  assert.equal(h.vendor.calls[0].timeoutMs, 30_000, "非回放任务沿用原路由时限，不受 90 秒预算影响");
});

test("B2 任务取消（首轮进行中）：迟到的合法结果写不进终态、额度释放、不推送、不再付费调用", async () => {
  const h = replayHarness();
  const task = createReplayTask(h.store);
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  await withUpstream({ qwen: [async () => { await gate; return okCompletion(VALID_INSIGHT); }] }, async (requests) => {
    const run = h.executor.run(task.id);
    await new Promise((resolve) => setImmediate(resolve));
    h.store.cancel(task.id);
    release();
    assert.equal(await run, "cancelled");
    assert.equal(requests.qwen.length, 1, "取消后不得再发任何请求");
  });
  assert.equal(h.store.get(task.id), null, "取消即整行销毁，迟到结果无处可写");
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.pushes.length, 0);
});

test("B2 额度不足：模型一次都不会被调用", async () => {
  const h = harness();
  h.quota.reserve = () => ({ allowed: false, reason: "quota_exceeded", userMessage: "本周洞察额度已用完" });
  const task = createReplayTask(h.store);
  await withUpstream({ qwen: [okCompletion(VALID_INSIGHT)] }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "failed");
    assert.equal((requests.qwen ?? []).length, 0);
  });
  assert.equal(h.quota.calls.commit, 0);
});

// ────────────────────────── 租约 / 重领 / 回执（真实文件库 + 调度列 + 真实额度台账） ──────────────────────────

const LEASE_KEY = randomBytes(32).toString("base64");
const LEASE_MS = 30_000;
/** 模拟 D1 调度迁移（与 cloud-task-scheduler.test.js 同口径）：只增列、只加索引 */
const D1_COLUMNS = `
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN quota_mode TEXT;
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN claim_generation INTEGER NOT NULL DEFAULT 0;
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN lease_until_ms INTEGER;
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN attempt_count INTEGER NOT NULL DEFAULT 0;
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN next_run_at_ms INTEGER;
  CREATE INDEX IF NOT EXISTS idx_b_replay_runnable ON agent_cloud_analysis_tasks(status, next_run_at_ms, created_at_ms);
`;

async function withTempDir(run) {
  const dir = mkdtempSync(join(tmpdir(), "holo-b-replay-"));
  try {
    return await run(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true }); // 测试自己创建的临时目录
  }
}

function openDb(dir) {
  const database = createDatabase({ dbPath: join(dir, "lease.db") });
  const columns = new Set(database.db.prepare("PRAGMA table_info(agent_cloud_analysis_tasks)").all().map((column) => column.name));
  if (!columns.has("quota_mode")) database.db.exec(D1_COLUMNS);
  return database;
}

const until = async (condition) => {
  for (let i = 0; i < 500; i += 1) {
    if (condition()) return;
    await new Promise((resolve) => setImmediate(resolve));
  }
  throw new Error("等待条件超时");
};

/** 带调度列、真实额度台账、事件记录的回放执行器 */
function makeLeaseExecutor(database, { vendor, clock, extras = {} }) {
  const events = [];
  const pushes = [];
  const store = createCloudAnalysisTaskStore(database.db, { encryptionKey: LEASE_KEY });
  const ledger = createQuotaActionLedgerStore(database.db, { now: () => new Date(clock.now()) });
  const executor = createCloudAnalysisExecutor({
    taskStore: store,
    providers: new Map([["deepseek", { complete: async () => { throw new Error("基础路由不应被调用"); } }], ["qwen", vendor]]),
    route: { provider: "qwen", model: "qwen3.7-flash", temperature: 0.3, maxTokens: 4096 },
    clock,
    log: () => {},
    quotaLedger: ledger,
    entitlementResolver: { resolve: (deviceId) => ({ usageSubjectId: `purchase:${deviceId}`, tier: "free" }) },
    pushNotifier: { notifyTaskCompleted: async (deviceId, payload) => pushes.push(payload) },
    businessEvents: { record: (event) => events.push(event) },
    injectedQuestionTimeResolver: { resolveQuestionTime: async () => null },
    ...extras,
  });
  const row = (taskId) => database.db.prepare("SELECT * FROM agent_cloud_analysis_tasks WHERE id = ?").get(taskId);
  const ledgerRows = (taskId) => database.db.prepare("SELECT status FROM quota_action_ledger WHERE action_id LIKE ? ORDER BY rowid").all(`%${taskId}`);
  const output = (taskId) => JSON.parse(store.getDecrypted(taskId, ["result"]).result).output;
  return { executor, store, row, ledgerRows, output, events, pushes };
}

function seedReplay(store, deviceId, snapshot = { periodType: "weekly" }) {
  const task = store.create({ deviceId, question: "本月", taskType: "period_replay" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(snapshot) });
  return task;
}

/** 挂起直到测试显式放行；calls 记录真实上游请求数 */
function gatedVendor() {
  const calls = [];
  let release = () => {};
  const gate = new Promise((resolve) => { release = resolve; });
  return { calls, release: () => release(), complete: async (request) => { calls.push(request); await gate; return completion(VALID_INSIGHT); } };
}

test("B2 无健康权限：上下文没有 health 时模型给健康卡 → 按编造拒绝；修复后无健康卡才交付，仍给健康卡则失败释放", async () => {
  const rejectedThenClean = vendorHarness([insight([healthCard()]), insight([overviewCard("o1")])]);
  const clean = createReplayTask(rejectedThenClean.store, { snapshot: NO_HEALTH_CONTEXT });
  assert.equal(await rejectedThenClean.executor.run(clean.id), "completed");
  assert.equal(rejectedThenClean.vendor.calls.length, 2);
  assert.deepEqual(names(rejectedThenClean.events, "rejected").map((event) => event.reason), ["invalid_schema.health_without_context"]);
  assert.deepEqual(savedOutput(rejectedThenClean, clean.id).cards.map((card) => [card.id, card.moduleHint]), [["o1", undefined]], "交付内容里不得有健康卡");

  const twiceHealth = vendorHarness([insight([healthCard()]), insight([healthCard()])]);
  const failed = createReplayTask(twiceHealth.store, { snapshot: NO_HEALTH_CONTEXT });
  assert.equal(await twiceHealth.executor.run(failed.id), "failed");
  assert.equal(twiceHealth.vendor.calls.length, 2, "只修一次");
  assert.equal(twiceHealth.quota.calls.release, 1, "失败释放额度");
  assert.equal(twiceHealth.quota.calls.commit, 0);
  assert.equal(twiceHealth.store.getDecrypted(failed.id, ["result"]).result, null, "编造的健康卡不得进入业务数据");
});

test("B2 任务重领：租约失效被新代次接管后，旧执行者迟到结果不写入、额度只扣一次、不重复推送", async () => withTempDir(async (dir) => {
  const database = openDb(dir);
  const firstVendor = gatedVendor();
  const first = makeLeaseExecutor(database, { vendor: firstVendor, clock: makeClock(Date.UTC(2026, 11, 21, 8)) , extras: { scheduling: { leaseMs: LEASE_MS } } });
  const task = seedReplay(first.store, "device-lease");
  const firstRun = first.executor.run(task.id);
  await until(() => firstVendor.calls.length === 1);
  assert.equal(first.row(task.id).claim_generation, 1);

  // 另一实例在租约过期后接管（代次 +1）并完成
  const second = makeLeaseExecutor(database, {
    vendor: { calls: [], async complete(request) { this.calls.push(request); return completion(VALID_INSIGHT.replace("平稳的一周", "第二代的结果")); } },
    clock: makeClock(Date.UTC(2026, 11, 21, 8) + LEASE_MS + 1_000),
    extras: { scheduling: { leaseMs: LEASE_MS } },
  });
  second.executor.resume();
  await second.executor.quiesce();
  assert.equal(second.row(task.id).status, "completed");
  assert.equal(second.row(task.id).claim_generation, 2);

  // 第一代这时才拿到结果：已失去资格，写不进任何东西
  firstVendor.release();
  const firstOutcome = await firstRun;
  await first.executor.quiesce();
  assert.equal(firstOutcome, "completed", "run() 返回的是任务最终状态（由新代次完成）");
  assert.ok(second.output(task.id).includes("第二代的结果"), "结果不被旧执行者改写");
  assert.equal(first.pushes.length, 0, "旧执行者不得发完成通知");
  assert.equal(second.pushes.length, 1);
  assert.deepEqual(second.ledgerRows(task.id).map((row) => row.status), ["committed"], "额度只扣一次");
  assert.equal(second.row(task.id).attempt_count, 2, "旧执行者不得再触发重排");
}));

test("B2 租约变化后修复轮不再发起：首轮输出被拒的同时租约被接管 → 旧执行者不发第二次付费请求", async () => withTempDir(async (dir) => {
  const database = openDb(dir);
  const vendor = { calls: [], async complete(request) {
    this.calls.push(request);
    // 首轮：返回会被拒的输出，并在此之前让任务失去资格（代次被接管）
    database.db.prepare("UPDATE agent_cloud_analysis_tasks SET claim_generation = claim_generation + 1 WHERE id = ?").run(task.id);
    return completion(insight([{ id: "x", type: "mood", title: "t", body: "b" }]));
  } };
  const start = Date.UTC(2026, 11, 21, 9);
  const exec = makeLeaseExecutor(database, { vendor, clock: makeClock(start), extras: { scheduling: { leaseMs: LEASE_MS } } });
  const task = seedReplay(exec.store, "device-lease-repair");
  // 旧行仍是 running（新代次尚未真正领取）；旧执行者按「失去资格」中止，不写任何终态
  assert.equal(await exec.executor.run(task.id), "running");
  assert.equal(exec.row(task.id).status, "running", "旧执行者不改终态");
  assert.equal(vendor.calls.length, 1, "租约变化后不得再发修复轮");
  assert.deepEqual(names(exec.events, "rejected").length, 0, "失去资格后连 rejected 事件都不记（避免污染统计）");
  assert.equal(exec.pushes.length, 0);
  assert.deepEqual(exec.ledgerRows(task.id).map((row) => row.status).filter((status) => status === "committed"), [], "无提交");
}));

test("B2 重复 ACK 与重复回执幂等：多次 consumeResult 不抛错、状态仍 completed、额度不重复处理", async () => {
  const h = harness();
  const task = createReplayTask(h.store);
  await withUpstream({ qwen: [okCompletion(VALID_INSIGHT)] }, async () => {
    assert.equal(await h.executor.run(task.id), "completed");
  });
  const resultOnce = h.store.getDecrypted(task.id, ["result"]).result;
  assert.ok(resultOnce);
  h.store.consumeResult(task.id);
  assert.equal(h.store.getDecrypted(task.id, ["result"]).result, null, "回执后结果不可再读");
  assert.equal(h.store.get(task.id).status, "completed");
  assert.doesNotThrow(() => h.store.consumeResult(task.id), "重复 ACK 幂等");
  assert.doesNotThrow(() => h.store.consumeResult(task.id));
  assert.equal(h.store.get(task.id).status, "completed");
  assert.equal(h.quota.calls.commit, 1, "额度只提交一次");
  assert.equal(h.quota.calls.release, 0);
  assert.equal(h.pushes.length, 1, "推送不因重复 ACK 重发");
});

// ────────────────────────── 独立复审 P1-1：健康可用性按真实对象形态判断 ──────────────────────────

test("P1-1 未授权（{kind:notAvailable}）时模型给健康卡 → 拒绝；修复仍给 → 失败释放、不写入结果", async () => {
  const h = vendorHarness([insight([healthCard()]), insight([healthCard()])]);
  const task = createReplayTask(h.store, { snapshot: NOT_AVAILABLE_CONTEXT });
  assert.equal(await h.executor.run(task.id), "failed", "未授权不得交付健康卡");
  assert.equal(h.vendor.calls.length, 2, "只修一次");
  assert.deepEqual(names(h.events, "rejected").map((event) => event.reason),
    ["invalid_schema.health_without_context", "invalid_schema.health_without_context"]);
  assert.equal(h.quota.calls.release, 1, "修复失败释放额度");
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.store.getDecrypted(task.id, ["result"]).result, null, "编造的健康内容不得进入业务数据（也就不会进入记忆）");
});

test("P1-1 health 为空对象 / 未知取值 → 不默认有数据：健康卡按编造拒绝", async () => {
  for (const snapshot of [HEALTH_EMPTY_OBJECT_CONTEXT, JSON.stringify(healthOf({ kind: "mystery" })), JSON.stringify(healthOf("notAvailable"))]) {
    const h = vendorHarness([insight([healthCard()]), insight([overviewCard("o1")])]);
    const task = createReplayTask(h.store, { snapshot });
    assert.equal(await h.executor.run(task.id), "completed", undefined);
    assert.equal(names(h.events, "rejected")[0].reason, "invalid_schema.health_without_context", `素材：${snapshot}`);
    assert.deepEqual(savedOutput(h, task.id).cards.map((card) => card.id), ["o1"]);
  }
});

test("P1-1 部分可用（{kind:partiallyAvailable}）→ 健康卡允许并做兼容转换", async () => {
  const h = vendorHarness([insight([healthCard()])]);
  const task = createReplayTask(h.store, { snapshot: HEALTH_PARTIAL_CONTEXT });
  assert.equal(await h.executor.run(task.id), "completed");
  assert.equal(h.vendor.calls.length, 1);
  assert.equal(savedOutput(h, task.id).cards[0].moduleHint, "health");
  assert.equal(savedOutput(h, task.id).cards[0].type, "overview");
});

test("P1-1 另一种表达：overview + moduleHint=health + healthSummary 证据，无健康素材时同样拒绝；有素材时统一记忆准入", async () => {
  const hintedCard = (extra = {}) => overviewCard("o9", {
    moduleHint: "health", title: "本期健康盘点",
    evidence: [{ id: "he1", label: "本期日均睡眠 7.2 小时", date: null, sourceType: "healthSummary" }], ...extra,
  });
  const denied = vendorHarness([insight([hintedCard()]), insight([hintedCard()])]);
  const deniedTask = createReplayTask(denied.store, { snapshot: NO_HEALTH_CONTEXT });
  assert.equal(await denied.executor.run(deniedTask.id), "failed", "换个写法不能绕过授权检查");
  assert.deepEqual(names(denied.events, "rejected").map((event) => event.reason), ["invalid_schema.health_without_context", "invalid_schema.health_without_context"]);
  assert.equal(denied.quota.calls.release, 1);

  // 有健康素材：带 healthSummary 证据的 overview 卡保留证据，但 memoryCandidate 与 health 卡同一规则被丢弃
  const allowed = vendorHarness([insight([overviewCard("o8", {
    evidence: [{ id: "he1", label: "本期日均睡眠 7.2 小时", date: null, sourceType: "healthSummary" }],
    memoryCandidate: { subjectKey: "sleep", semanticType: "stablePattern", displaySummary: "睡得稳", aiUseSummary: "x" },
  })])]);
  const allowedTask = createReplayTask(allowed.store, { snapshot: HEALTH_CONTEXT });
  assert.equal(await allowed.executor.run(allowedTask.id), "completed");
  const card = savedOutput(allowed, allowedTask.id).cards[0];
  assert.equal(card.moduleHint, "health", "健康归属被补齐");
  assert.equal(card.evidence[0].sourceType, "healthSummary", "健康证据保留");
  assert.equal(Object.hasOwn(card, "memoryCandidate"), false, "健康域不进入长期记忆候选");
});

// ────────────────────────── 独立复审 P2：任务剩余时间不足时零外发 ──────────────────────────

test("P2 任务 TTL 1 秒：剩余不足一次最短调用 → 零外发、明确失败、额度释放", async () => {
  const h = harness();
  const task = createReplayTask(h.store, { now: h.clock.now(), ttlMs: 1_000 });
  await withUpstream({ qwen: [okCompletion(VALID_INSIGHT)] }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "expired", "到期前已不够一次最短调用：按到期收尾");
    assert.equal((requests.qwen ?? []).length, 0, "不得发出任何模型请求");
  });
  assert.equal(h.quota.calls.release, 1, "额度释放");
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.store.getDecrypted(task.id, ["result"]).result, null);
  assert.equal(names(h.events, "rejected").length, 0);
});

test("P2 恰好边界：任务剩余 = 最短调用 15 秒 + 收尾 8 秒 → 发一次，timeoutMs = 15000；少 1 毫秒则零外发", async () => {
  const start = Date.UTC(2026, 11, 21, 8);
  const quota = makeQuotaLedger();
  const build = (ttlMs) => {
    const vendor = makeVendor("qwen", [VALID_INSIGHT]);
    const h = makeHarness({ vendors: { deepseek: makeVendor("deepseek"), qwen: vendor }, startMs: start,
      extras: { insightRoute: QWEN_INSIGHT, quotaLedger: quota, entitlementResolver: { resolve: () => ({ usageSubjectId: "subj-1", tier: "free" }) } } });
    return { h, vendor, task: createReplayTask(h.store, { now: h.clock.now(), ttlMs }) };
  };
  const edge = build(15_000 + 8_000);
  assert.equal(await edge.h.executor.run(edge.task.id), "completed");
  assert.equal(edge.vendor.calls.length, 1);
  assert.equal(edge.vendor.calls[0].timeoutMs, 15_000, "收尾时间只扣一次：23 秒 − 8 秒 = 15 秒");

  const short = build(15_000 + 8_000 - 1);
  assert.equal(await short.h.executor.run(short.task.id), "failed", "差 1 毫秒也不外发：以明确失败收尾（任务未到期，不走销毁）");
  assert.equal(short.vendor.calls.length, 0);
});

test("P2 修复前过期：首轮 52 秒返回坏输出，任务 60 秒到期 → 不发修复轮、失败释放", async () => {
  const h = replayHarness();
  const task = createReplayTask(h.store, { now: h.clock.now(), ttlMs: 60_000 });
  await withUpstream({ qwen: [() => { h.clock.advance(52_000); return okCompletion("坏输出"); }] }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "failed");
    assert.equal(requests.qwen.length, 1, "剩余 0 秒：不发修复");
  });
  assert.equal(h.quota.calls.release, 1);
});

// ────────────────────────── 二次复审：健康证据不等于卡型 ──────────────────────────

const healthEvidence = [{ id: "e1", label: "本期日均睡眠7小时", date: null, sourceType: "healthSummary" }];
/** 首卡带健康证据；type 传 undefined 表示整张卡缺 type 字段 */
const withHealthEvidence = (type, extra = {}) => {
  const { type: _omitted, ...bare } = overviewCard("c1");
  return insight([{ ...bare, ...(type === undefined ? {} : { type }), evidence: healthEvidence, ...extra }]);
};

test("二次复审：带健康证据的合法卡型保留原卡型（anomaly 含严重度 / cross_domain / overview），不被改写成概览", async () => {
  const cases = [
    { type: "anomaly", extra: { anomalySeverity: "warning" }, expect: (card) => [card.type, card.anomalySeverity] },
    { type: "cross_domain", extra: {}, expect: (card) => card.type },
    { type: "overview", extra: {}, expect: (card) => [card.type, card.moduleHint] },
  ];
  for (const item of cases) {
    const h = vendorHarness([withHealthEvidence(item.type, item.extra)]);
    const task = createReplayTask(h.store, { snapshot: HEALTH_CONTEXT });
    assert.equal(await h.executor.run(task.id), "completed", `type=${item.type}`);
    assert.equal(h.vendor.calls.length, 1, "合法卡型首次即交付");
    const card = savedOutput(h, task.id).cards[0];
    assert.deepEqual(item.expect(card), item.type === "overview" ? ["overview", "health"] : item.type === "anomaly" ? ["anomaly", "warning"] : "cross_domain");
    assert.deepEqual(card.evidence, healthEvidence, "健康证据原样保留");
    assert.equal(h.quota.calls.commit, 1);
  }
});

test("二次复审：卡型缺失或未知（即使带健康证据）→ 按 card_type 拒绝；修复仍错则不落库、只释放一次", async () => {
  for (const bad of [withHealthEvidence(undefined), withHealthEvidence("alien")]) {
    const h = vendorHarness([bad, bad]);
    const task = createReplayTask(h.store, { snapshot: HEALTH_CONTEXT });
    assert.equal(await h.executor.run(task.id), "failed", "连续两次错误不落库");
    assert.equal(h.vendor.calls.length, 2, "最多修复一次");
    assert.deepEqual(names(h.events, "rejected").map((event) => event.reason), ["invalid_schema.card_type", "invalid_schema.card_type"]);
    assert.equal(h.store.getDecrypted(task.id, ["result"]).result, null);
    assert.equal(h.quota.calls.release, 1);
    assert.equal(h.quota.calls.commit, 0);
    // 修复消息带卡型白名单
    assert.match(h.vendor.calls[1].messages.at(-1).content, /habit \/ finance/);
  }
});

test("二次复审：无授权对照——合法卡型引用健康证据，素材不可用时同样拒绝（证据本身就是健康内容）", async () => {
  for (const snapshot of [NOT_AVAILABLE_CONTEXT, NO_HEALTH_CONTEXT]) {
    const h = vendorHarness([withHealthEvidence("anomaly", { anomalySeverity: "warning" }), withHealthEvidence("anomaly", { anomalySeverity: "warning" })]);
    const task = createReplayTask(h.store, { snapshot });
    assert.equal(await h.executor.run(task.id), "failed");
    assert.equal(names(h.events, "rejected")[0].reason, "invalid_schema.health_without_context");
    assert.equal(h.quota.calls.release, 1);
    assert.equal(h.store.getDecrypted(task.id, ["result"]).result, null);
  }
});

