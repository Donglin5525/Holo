import assert from "node:assert/strict";
import { test } from "node:test";
import { randomBytes } from "node:crypto";

import { createDatabase } from "../src/db/database.js";
import { createCloudAnalysisTaskStore } from "../src/agent/cloudAnalysisTaskStore.js";
import {
  createCloudAnalysisExecutor,
  extractSnapshotTimezoneOffsetMinutes,
  formatLocalDay,
} from "../src/agent/cloudAnalysisExecutor.js";
import { createCloudAnalysisQueryEngine } from "../src/agent/cloudAnalysisQueryEngine.js";
import { insightMaxTokensFor } from "../src/config.js";

const TEST_KEY = randomBytes(32).toString("base64");

const SNAPSHOT = {
  version: 1,
  datasets: {
    "finance.transactions": {
      fields: [
        { name: "date", type: "date" },
        { name: "category", type: "text" },
        { name: "merchant", type: "text" },
        { name: "amount", type: "number", unit: "元" },
      ],
      rows: [
        { date: "2026-08-01", category: "餐饮", merchant: "麦当劳", amount: -32 },
        { date: "2026-08-02", category: "餐饮", merchant: "星巴克", amount: -42 },
        { date: "2026-08-03", category: "交通", merchant: "滴滴", amount: -18 },
        { date: "2026-08-04", category: "餐饮", merchant: "麦当劳", amount: -28 },
        { date: "2026-08-05", category: "购物", merchant: "京东", amount: -199 },
      ],
    },
  },
  statics: {
    profile: { nickname: "测试用户", timezone: "Asia/Shanghai" },
  },
};

function agentJson(status, extra = {}) {
  return JSON.stringify({ status, reasoning: "r", toolRequests: [], claims: [], warnings: [], ...extra });
}

function makeProvider(responses) {
  const calls = [];
  return {
    calls,
    async complete(request) {
      calls.push(request);
      const next = responses.shift();
      if (!next) throw new Error("PROVIDER_EXHAUSTED");
      return {
        choices: [{ index: 0, message: { role: "assistant", content: next }, finish_reason: "stop" }],
        usage: { prompt_tokens: 10, completion_tokens: 5 },
      };
    },
  };
}

function makeExecutor(provider, extras = {}) {
  const database = createDatabase({ dbPath: ":memory:" });
  const store = createCloudAnalysisTaskStore(database.db, { encryptionKey: TEST_KEY });
  const executor = createCloudAnalysisExecutor({
    taskStore: store,
    providers: new Map([["fake", provider]]),
    route: { provider: "fake", model: "m", temperature: 0.2, maxTokens: 1024 },
    providerRetries: 1,
    log: () => {},
    // 既有用例默认跳过解析员（mock 响应序列不含解析员调用）；
    // 解析员用例显式传 injectedQuestionTimeResolver: undefined 走真解析员。
    injectedQuestionTimeResolver: { resolveQuestionTime: async () => null },
    ...extras,
  });
  return { database, store, executor };
}

// —— 周期回放（period_replay）单轮生成（2026-09-01 云端化统一）——

function makeQuotaLedger({ allowed = true } = {}) {
  const calls = { commit: 0, release: 0 };
  return {
    calls,
    reserve() {
      return allowed
        ? { allowed: true, subjectId: "s", tier: "free", quotaType: "memoryInsight", actionId: "a", periodKey: "p" }
        : { allowed: false, reason: "quota_exceeded", userMessage: "本周洞察额度已用完" };
    },
    commit() { calls.commit += 1; },
    release() { calls.release += 1; },
  };
}

const RESOLVER = { resolve: () => ({ usageSubjectId: "subj-1", tier: "free" }) };

// 合法洞察输出（title/summary 非空、summary ≤240 字、cards 1~8 张）：period_replay 校验的最小形态
const VALID_INSIGHT = JSON.stringify({
  title: "平稳的一周",
  summary: "这一周节奏平稳，记账和打卡都保持得不错。",
  cards: [{ id: "c1", type: "overview", title: "概览", body: "本周整体平稳。", evidence: [] }],
  suggestedQuestions: [],
});

test("period_replay：素材→单轮生成→complete+推送「回放已生成」+额度提交", async () => {
  const provider = makeProvider([VALID_INSIGHT]);
  // period_replay 不走 Agent 循环——第一轮 provider 响应直接作为生成输出
  const pushes = [];
  const quota = makeQuotaLedger();
  const { store, executor } = makeExecutor(provider, {
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
    pushNotifier: { notifyTaskCompleted: async (deviceId, payload) => pushes.push({ deviceId, payload }) },
  });

  const task = store.create({ deviceId: "device-replay", question: "本月", taskType: "period_replay" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify({ period: "2026-08", summary: "素材含健康摘要" }) });

  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.kind, "period_replay");
  assert.equal(result.output, VALID_INSIGHT);
  // 额度：提交且未释放
  assert.equal(quota.calls.commit, 1);
  assert.equal(quota.calls.release, 0);
  // 推送文案区分任务类型
  assert.equal(pushes.length, 1);
  assert.equal(pushes[0].payload.title, "回放已生成");
  // 路由字段：iOS 点通知直达结果卡的依据（custom 经 APNs sender 平铺到 payload 顶层）
  assert.equal(pushes[0].payload.custom.taskId, task.id);
  assert.equal(pushes[0].payload.custom.taskType, "period_replay");
  assert.equal(pushes[0].payload.category, "CLOUD_ANALYSIS_DONE");
  // 完成即焚仍适用
  assert.ok(store.isDataDestroyed(task.id));
});

test("period_replay：额度不足→直接 failed（不调模型、失败原因回传）", async () => {
  const provider = makeProvider([]);
  const quota = makeQuotaLedger({ allowed: false });
  const { store, executor } = makeExecutor(provider, {
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
  });
  const task = store.create({ deviceId: "d", question: "本月", taskType: "period_replay" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify({ p: 1 }) });

  assert.equal(await executor.run(task.id), "failed");
  assert.equal(provider.calls.length, 0, "额度不足不得调用模型");
  const row = store.getDecrypted(task.id, ["failureReason"]);
  assert.ok(row.failureReason.includes("额度"));
});

test("period_replay：生成失败→额度释放+failed", async () => {
  const provider = makeProvider([]); // provider 立即耗尽 → 抛错
  const quota = makeQuotaLedger();
  const { store, executor } = makeExecutor(provider, {
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
  });
  const task = store.create({ deviceId: "d", question: "本月", taskType: "period_replay" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify({ p: 1 }) });

  assert.equal(await executor.run(task.id), "failed");
  assert.equal(quota.calls.release, 1);
  assert.equal(quota.calls.commit, 0);
});

// —— period_replay 输出校验（2026-12-04 洞察可信度方案 M1）——
// 流成功即提交额度的旧行为会让「模型吐了坏 JSON」变成「额度已扣、用户拿到失败」。
// 现在：完成前先做基础校验，不合格重试 1 次，仍不合格释放额度并标 failed。

async function runReplayWith(responses, extras = {}) {
  const provider = makeProvider(responses);
  const pushes = [];
  const quota = makeQuotaLedger();
  const { store, executor } = makeExecutor(provider, {
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
    pushNotifier: { notifyTaskCompleted: async (deviceId, payload) => pushes.push({ deviceId, payload }) },
    ...extras,
  });
  const task = store.create({ deviceId: "d", question: "本周", taskType: "period_replay" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify({ periodType: "weekly" }) });
  const status = await executor.run(task.id);
  return { status, provider, quota, pushes, store, task };
}

test("period_replay 校验：```json 代码块包裹的合法输出照常通过（与 iOS 解析器同口径）", async () => {
  const fenced = "```json\n" + VALID_INSIGHT + "\n```";
  const { status, provider, quota } = await runReplayWith([fenced]);
  assert.equal(status, "completed");
  assert.equal(provider.calls.length, 1);
  assert.equal(quota.calls.commit, 1);
});

test("period_replay 校验：前后带说明文字的 JSON（首尾花括号提取）照常通过", async () => {
  const { status, quota } = await runReplayWith(["好的，结果如下：" + VALID_INSIGHT + " 以上。"]);
  assert.equal(status, "completed");
  assert.equal(quota.calls.commit, 1);
});

test("period_replay 校验：首次输出不是 JSON、第二次合法 → 重试 1 次后 completed，只提交 1 次额度", async () => {
  const { status, provider, quota, pushes } = await runReplayWith(["这周你过得不错！", VALID_INSIGHT]);
  assert.equal(status, "completed");
  assert.equal(provider.calls.length, 2, "无效输出应重试恰好 1 次");
  assert.equal(quota.calls.commit, 1);
  assert.equal(quota.calls.release, 0);
  assert.equal(pushes.length, 1);
});

test("period_replay 校验：两次都无效 → failed、释放额度、不提交、不推送完成", async () => {
  const { status, provider, quota, pushes, store, task } = await runReplayWith([
    "不是 JSON",
    JSON.stringify({ title: "只有标题" }),
  ]);
  assert.equal(status, "failed");
  assert.equal(provider.calls.length, 2, "最多只重试 1 次，成本上限 2 倍");
  assert.equal(quota.calls.commit, 0);
  assert.equal(quota.calls.release, 1);
  assert.equal(pushes.length, 0);
  assert.ok(store.getDecrypted(task.id, ["failureReason"]).failureReason.length > 0);
});

test("period_replay 校验：cards 为空 / 超过 8 张 / summary 超 240 字 都判无效", async () => {
  const bad = [
    { title: "t", summary: "s", cards: [] },
    { title: "t", summary: "s", cards: Array.from({ length: 9 }, (_, i) => ({ id: `c${i}` })) },
    { title: "t", summary: "字".repeat(241), cards: [{ id: "c" }] },
  ];
  for (const payload of bad) {
    const { status, quota } = await runReplayWith([JSON.stringify(payload), JSON.stringify(payload)]);
    assert.equal(status, "failed", JSON.stringify(payload).slice(0, 40));
    assert.equal(quota.calls.release, 1);
  }
});

test("period_replay：素材缺失→failed 不进 running", async () => {
  const provider = makeProvider([]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d", question: "本月", taskType: "period_replay" });
  // 不上传素材直接触发（模拟启动扫描孤儿）
  store.transition(task.id, "queued");
  assert.equal(await executor.run(task.id), "failed");
});

// —— 回放摘要归纳（replay_digest，2026-09-05 摘要云端化）——

test("replay_digest：素材→单轮生成→complete+即焚；走 digestRoute、不推送不碰额度", async () => {
  const provider = makeProvider(['{"cumulativeDigest":"8月吃了5次麦当劳","coveredRangeStart":"2026-08-01","coveredRangeEnd":"2026-08-31","keyPatterns":[],"trackedGoals":[]}']);
  const quota = makeQuotaLedger();
  const pushes = [];
  const { store, executor } = makeExecutor(provider, {
    digestRoute: { provider: "fake", model: "digest-m", temperature: 0.2, maxTokens: 4096, reasoningEffort: "low" },
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
    pushNotifier: { notifyTaskCompleted: async (deviceId, payload) => pushes.push(payload) },
  });

  const material = JSON.stringify({ oldDigest: "7月…", newReplay: { title: "8月回放" } });
  const task = store.create({ deviceId: "device-digest", question: "replay_digest", taskType: "replay_digest" });
  store.attachSnapshot({ id: task.id, snapshot: material });

  assert.equal(await executor.run(task.id), "completed");
  // 路由选择：digestRoute 的 model 与 low 思考档到达 provider（与 direct 调用同档位）
  assert.equal(provider.calls.length, 1);
  assert.equal(provider.calls[0].model, "digest-m");
  assert.equal(provider.calls[0].reasoningEffort, "low");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.kind, "replay_digest");
  assert.ok(result.output.includes("cumulativeDigest"));
  // 静默维护：无推送、无会员额度
  assert.equal(pushes.length, 0);
  assert.equal(quota.calls.commit, 0);
  assert.equal(quota.calls.release, 0);
  // 完成即焚仍适用
  assert.ok(store.isDataDestroyed(task.id));
});

test("replay_digest：空输出→failed；素材缺失→failed 不进 running", async () => {
  const provider = makeProvider(["   "]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d", question: "replay_digest", taskType: "replay_digest" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify({ oldDigest: null }) });

  assert.equal(await executor.run(task.id), "failed");
  const row = store.getDecrypted(task.id, ["failureReason"]);
  assert.ok(row.failureReason.includes("摘要"));

  const provider2 = makeProvider([]);
  const { store: store2, executor: executor2 } = makeExecutor(provider2);
  const task2 = store2.create({ deviceId: "d", question: "replay_digest", taskType: "replay_digest" });
  store2.transition(task2.id, "queued");
  assert.equal(await executor2.run(task2.id), "failed");
});

test("查询引擎：filter+groupBy+sum 输出 iOS 同构结构", () => {
  const engine = createCloudAnalysisQueryEngine();
  const result = engine.execute({
    source: "finance.transactions",
    filters: [{ field: "category", operation: "equal", value: { type: "text", text: "餐饮" } }],
    groupBy: [{ type: "field", field: "merchant" }],
    aggregations: [
      { id: "total", operation: "sum", field: "amount", unit: "元" },
      { id: "times", operation: "count" },
    ],
    derivations: [],
    limit: 10,
    evidenceLimit: 5,
  }, SNAPSHOT, { toolRequestID: "t1", tool: "finance" });
  assert.equal(result.status, "success");
  assert.equal(result.toolRequestID, "t1");
  const byKey = {};
  for (const metric of result.metrics) {
    if (metric.metricKey.includes(".total.")) byKey[metric.comparison] = metric.value;
  }
  assert.equal(byKey["麦当劳"], -60);
  assert.equal(byKey["星巴克"], -42);
  // metricKey iOS 格式：dynamic.{source}.{id}.{group}，sanitize 为小写
  assert.ok(result.metrics[0].metricKey.startsWith("dynamic.finance_transactions.total."));
  // evidence 摘要为 iOS evidenceText 格式
  assert.ok(result.events[0].excerpt.includes("动态计算 dynamic."));
  assert.ok(result.events[0].excerpt.includes("公式："));
});

test("查询引擎：health.sleep 富字段日聚合（2026-09-10 健康域入快照）", () => {
  // 行结构 = iOS HoloHealthTool.sleepQueryRow 产出的字段身份证子集，
  // 云端模型据此可答「睡眠质量如何」（时长+深睡/REM+效率+入睡时间趋势）。
  const engine = createCloudAnalysisQueryEngine();
  const sleepSnapshot = {
    version: 1,
    datasets: {
      "health.sleep": {
        fields: [
          { name: "date", type: "date" },
          { name: "value", type: "number", unit: "小时", description: "每日睡眠时长" },
          { name: "deepHours", type: "number", unit: "小时" },
          { name: "remHours", type: "number", unit: "小时" },
          { name: "efficiency", type: "number", unit: "%" },
          { name: "bedtimeMinutes", type: "number", unit: "分钟" },
        ],
        rows: [
          { date: "2026-08-01", value: 7.5, deepHours: 1.8, remHours: 1.6, efficiency: 91, bedtimeMinutes: -30 },
          { date: "2026-08-02", value: 6.5, deepHours: 1.2, remHours: 1.2, efficiency: 85, bedtimeMinutes: 30 },
          { date: "2026-08-03", value: 8, deepHours: 2, remHours: 1.8, efficiency: 93, bedtimeMinutes: -15 },
        ],
      },
    },
  };
  const result = engine.execute({
    source: "health.sleep",
    filters: [],
    groupBy: [],
    aggregations: [
      { id: "avg_sleep", operation: "average", field: "value", unit: "小时" },
      { id: "avg_deep", operation: "average", field: "deepHours", unit: "小时" },
      { id: "avg_efficiency", operation: "average", field: "efficiency", unit: "%" },
    ],
    derivations: [],
    limit: 10,
    evidenceLimit: 5,
  }, sleepSnapshot, { toolRequestID: "h1", tool: "health" });
  assert.equal(result.status, "success");
  const byId = {};
  for (const metric of result.metrics) {
    if (metric.metricKey.includes(".avg_sleep.")) byId.sleep = metric.value;
    if (metric.metricKey.includes(".avg_deep.")) byId.deep = metric.value;
    if (metric.metricKey.includes(".avg_efficiency.")) byId.efficiency = metric.value;
  }
  // 引擎输出统一保留 4 位小数
  assert.equal(byId.sleep, 7.3333);
  assert.equal(byId.deep, 1.6667);
  assert.equal(byId.efficiency, 89.6667);
});

test("查询引擎：oneOf 与数值比较 + distinctCount", () => {
  const engine = createCloudAnalysisQueryEngine();
  const result = engine.execute({
    source: "finance.transactions",
    filters: [{
      field: "amount",
      operation: "lessThanOrEqual",
      value: { type: "number", number: -40 },
    }],
    groupBy: [],
    aggregations: [{ id: "merchants", operation: "distinctCount", field: "merchant" }],
    derivations: [],
    limit: 10,
    evidenceLimit: 5,
  }, SNAPSHOT);
  assert.equal(result.status, "success");
  assert.equal(result.metrics[0].value, 2);
  assert.equal(result.metrics[0].comparison, null);
});

test("查询引擎：expression/linearTrend/coverage 明确拒绝（模型降级换路）", () => {
  const engine = createCloudAnalysisQueryEngine();
  const result = engine.execute({
    source: "finance.transactions",
    filters: [],
    groupBy: [],
    aggregations: [{ id: "a", operation: "sum", field: "amount" }],
    derivations: [{ id: "d", operation: "expression" }],
    limit: 5,
    evidenceLimit: 5,
  }, SNAPSHOT);
  assert.equal(result.status, "error");
  assert.equal(result.error.code, "NOT_SUPPORTED_BY_CLOUD");
  assert.equal(result.error.recoverable, true);
});

test("执行器全循环：need_tools→工具结果→final_claims→完成即焚", async () => {
  const provider = makeProvider([
    agentJson("need_tools", {
      toolRequests: [{
        id: "t1",
        tool: "finance",
        query: "dynamic_query",
        parameters: {
          dynamicPlan: {
            source: "finance.transactions",
            filters: [],
            groupBy: [{ type: "field", field: "category" }],
            aggregations: [{ id: "cat_total", operation: "sum", field: "amount", unit: "元" }],
            derivations: [],
            limit: 10,
            evidenceLimit: 10,
          },
        },
      }],
    }),
    agentJson("final_claims", {
      title: "外卖撑起了这个月",
      narrativeSummary: "这个月餐饮上涨主要来自晚间外卖，其余支出平稳。",
      keyInsight: "晚间外卖与晚睡同时变多，像是一个节奏问题",
      claims: [{
        summary: "本月餐饮 102 元",
        displayText: "本月餐饮支出合计 102 元",
        // P0 交付核验：数字断言须引用本轮 Ledger 的 canonical metricKey 且数值对上
        // （餐饮 32+42+28=-102；中文分组 sanitize 后为 __）
        metricAssertions: [{
          metricKey: "dynamic.finance_transactions.cat_total.__",
          value: -102,
          baselineValue: null,
          unit: "元",
          comparison: "餐饮",
          evidenceIDs: [],
        }],
        evidenceIDs: ["dynamic-finance_transactions.cat_total.__"],
        type: "change",
        confidence: 0.8,
        interpretation: "餐饮集中在晚间，像是下班后不想做饭的节奏",
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);

  const task = store.create({ deviceId: "device-a", question: "分析我的支出结构" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  const status = await executor.run(task.id);
  assert.equal(status, "completed");

  // 模型收到了工具结果（含分组聚合值）
  const toolTurn = provider.calls[1].messages.find((m) => m.content?.startsWith("toolResults:"));
  assert.ok(toolTurn, "第二轮应携带 toolResults");
  const toolPayload = JSON.parse(toolTurn.content.slice("toolResults: ".length));
  assert.equal(toolPayload[0].status, "success");
  assert.equal(toolPayload[0].toolRequestID, "t1");
  assert.ok(toolPayload[0].metrics.length > 0);
  assert.ok(toolPayload[0].metrics[0].metricKey.startsWith("dynamic."));

  // 完成即焚：问题与快照密文清空，结果仍在等回传
  assert.ok(store.isDataDestroyed(task.id));
  const row = store.get(task.id);
  assert.notEqual(row.result_ciphertext, null);

  // 结果可解密回传
  const fetched = store.getDecrypted(task.id, ["result"]);
  const result = JSON.parse(fetched.result);
  assert.equal(result.claims.length, 1);
  assert.equal(result.engine, "cloud-m2a");
  // 温暖陪伴 P0 契约止损：叙事字段必须端到端保真落库，不允许在执行器层丢弃
  assert.equal(result.title, "外卖撑起了这个月");
  assert.equal(result.narrativeSummary, "这个月餐饮上涨主要来自晚间外卖，其余支出平稳。");
  assert.equal(result.keyInsight, "晚间外卖与晚睡同时变多，像是一个节奏问题");
  assert.equal(result.claims[0].interpretation, "餐饮集中在晚间，像是下班后不想做饭的节奏");
  assert.equal(result.claims[0].type, "change");
  assert.equal(result.claims[0].confidence, 0.8);
});

test("final_claims 叙事契约：模型未产出叙事字段时落 null，不伪造", async () => {
  const provider = makeProvider([
    agentJson("final_claims", {
      // 定性表述（无数字、无规律断言词）：本用例只验叙事字段契约；空台账下
      // 定性规律结论（2026-10-04 体检 R01 起）与数字 claim（S02 起）都会被
      // 交付核验撤回，不再作为本用例载荷。
      claims: [{
        displayText: "本月餐饮支出多发生在工作日",
        metricAssertions: [],
        evidenceIDs: ["finance.transactions#0"],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "device-b", question: "分析支出" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });
  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.narrativeSummary, null);
  assert.equal(result.keyInsight, null);
  assert.equal(result.claims[0].interpretation, null);
});

test("执行器：静态块直读 + 未知数据集返回可解释错误", async () => {
  const provider = makeProvider([
    agentJson("need_tools", {
      toolRequests: [
        { id: "t1", tool: "profile", query: "static", parameters: {} },
        { id: "t2", tool: "finance", query: "dynamic_query", parameters: { dynamicPlan: { source: "no.such.dataset", filters: [], groupBy: [], aggregations: [{ id: "a", operation: "count" }], derivations: [] } } },
      ],
    }),
    agentJson("final_claims", {
      claims: [{
        displayText: "档案与账务数据源均可读取",
        metricAssertions: [],
        evidenceIDs: [],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d", question: "q" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "completed");
  const toolTurn = provider.calls[1].messages.find((m) => m.content?.startsWith("toolResults:"));
  const payload = JSON.parse(toolTurn.content.slice("toolResults: ".length));
  assert.equal(payload[0].status, "success");
  assert.equal(payload[0].result.nickname, "测试用户");
  assert.equal(payload[1].status, "error");
  assert.equal(payload[1].error.code, "INVALID_DATASET");
});

test("执行器：provider 连续失败→任务 failed 且输入即焚", async () => {
  const provider = makeProvider([]); // 立即耗尽 → 全部重试失败
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d", question: "q" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "failed");
  const row = store.getDecrypted(task.id, ["failureReason"]);
  assert.ok(row.failureReason.includes("云端执行失败"));
  assert.ok(store.isDataDestroyed(task.id));
});

test("执行器：轮次耗尽→failed", async () => {
  const endless = Array.from({ length: 20 }, () => agentJson("need_more_analysis"));
  const provider = makeProvider(endless);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d", question: "q" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "failed");
  assert.ok(store.getDecrypted(task.id, ["failureReason"]).failureReason.includes("最大轮次"));
});

// —— 2026-08-31 验收修复：备注识别 + 证据回传 ——

/** 带备注与摘录的快照：模拟东林验收场景（音乐 3316 元，备注 TIMA音乐盛典）。 */
const NOTE_SNAPSHOT = {
  version: 1,
  datasets: {
    "finance.transactions": {
      fields: [
        { name: "date", type: "date", description: "交易日期" },
        { name: "amount", type: "number", unit: "元", description: "交易金额" },
        { name: "category", type: "text", description: "交易分类" },
        { name: "text", type: "text", description: "备注、说明和标签合并文本" },
      ],
      rows: [
        { id: "r1", occurredAt: "2026-08-15", date: "2026-08-15", amount: 3316, category: "音乐", text: "TIMA音乐盛典", excerpt: "8月15日 音乐 TIMA音乐盛典 -¥3316" },
        { id: "r2", occurredAt: "2026-08-20", date: "2026-08-20", amount: 45, category: "餐饮", text: "午餐", excerpt: "8月20日 餐饮 午餐 -¥45" },
        { id: "r3", occurredAt: "2026-08-21", date: "2026-08-21", amount: 120, category: "音乐", text: "专辑", excerpt: "8月21日 音乐 专辑 -¥120" },
      ],
    },
  },
};

test("目录：字段说明必须进工具目录（模型才知道 text 是备注）", async () => {
  const { buildCloudToolCatalog } = await import("../src/agent/cloudAnalysisQueryEngine.js");
  const catalog = buildCloudToolCatalog(NOTE_SNAPSHOT);
  assert.ok(catalog.includes("text:text(备注、说明和标签合并文本)"), "text 字段须带中文说明");
  assert.ok(catalog.includes("snapshot_rows"), "目录须声明行明细工具用法");
  assert.ok(catalog.includes("TIMA") === false, "目录不包含数据内容本身");
});

test("snapshot_rows：按分类过滤+金额倒序返回行摘录（含备注原文）", () => {
  const engine = createCloudAnalysisQueryEngine();
  const result = engine.sampleRows({
    source: "finance.transactions",
    filters: [{ field: "category", operation: "equal", value: { text: "音乐" } }],
    sortBy: "amount",
    sortDirection: "descending",
    limit: 3,
  }, NOTE_SNAPSHOT, { toolRequestID: "rows1", tool: "snapshot_rows" });
  assert.equal(result.status, "success");
  assert.equal(result.events.length, 2);
  assert.equal(result.events[0].excerpt, "8月15日 音乐 TIMA音乐盛典 -¥3316");
  assert.equal(result.events[1].excerpt, "8月21日 音乐 专辑 -¥120");
});

test("snapshot_rows：limit 钳制到 10、空结果返回 empty、未知数据集报可恢复错误", () => {
  const engine = createCloudAnalysisQueryEngine();
  const clamped = engine.sampleRows({ source: "finance.transactions", limit: 999 }, NOTE_SNAPSHOT);
  assert.ok(clamped.events.length <= 10);
  const empty = engine.sampleRows({
    source: "finance.transactions",
    filters: [{ field: "category", operation: "equal", value: { text: "不存在" } }],
  }, NOTE_SNAPSHOT);
  assert.equal(empty.status, "empty");
  const missing = engine.sampleRows({ source: "no.such" }, NOTE_SNAPSHOT);
  assert.equal(missing.status, "error");
  assert.equal(missing.error.code, "INVALID_DATASET");
  assert.equal(missing.error.recoverable, true);
});

// —— 2026-09-09 根治：_search 虚拟字段 + 未知字段显式报错 ——

test("_search：跨字段关键词命中备注与分类（猫砂补货误报回归）", () => {
  const engine = createCloudAnalysisQueryEngine();
  // 备注命中：商品名在 text 字段（提示词 v19 承诺的核心场景）
  const byNote = engine.sampleRows({
    source: "finance.transactions",
    filters: [{ field: "_search", operation: "contains", value: { type: "text", text: "TIMA" } }],
    sortBy: "date",
    sortDirection: "descending",
    limit: 10,
  }, NOTE_SNAPSHOT);
  assert.equal(byNote.status, "success");
  assert.equal(byNote.events.length, 1);
  assert.ok(byNote.events[0].excerpt.includes("TIMA音乐盛典"));
  // 分类命中：_search 同时覆盖目录声明的全部 text 字段
  const byCategory = engine.execute({
    source: "finance.transactions",
    filters: [{ field: "_search", operation: "contains", value: { type: "text", text: "音乐" } }],
    groupBy: [],
    aggregations: [{ id: "n", operation: "count" }],
    derivations: [],
    limit: 10,
    evidenceLimit: 10,
  }, NOTE_SNAPSHOT);
  assert.equal(byCategory.status, "success");
  assert.equal(byCategory.metrics[0].value, 2);
});

test("_search：仅允许 contains，其他操作报可恢复错误", () => {
  const engine = createCloudAnalysisQueryEngine();
  const result = engine.sampleRows({
    source: "finance.transactions",
    filters: [{ field: "_search", operation: "equal", value: { type: "text", text: "猫砂" } }],
  }, NOTE_SNAPSHOT);
  assert.equal(result.status, "error");
  assert.equal(result.error.code, "INVALID_PARAMS");
  assert.equal(result.error.recoverable, true);
});

test("未知字段：snapshot_rows 与 dynamicPlan 一律报 UNKNOWN_FIELD，不再静默返回空", () => {
  const engine = createCloudAnalysisQueryEngine();
  const rows = engine.sampleRows({
    source: "finance.transactions",
    filters: [{ field: "note", operation: "contains", value: { type: "text", text: "猫砂" } }],
  }, NOTE_SNAPSHOT);
  assert.equal(rows.status, "error");
  assert.equal(rows.error.code, "UNKNOWN_FIELD");
  assert.equal(rows.error.recoverable, true);
  assert.ok(rows.error.message.includes("note"), "错误须点名拼错的字段");
  assert.ok(rows.error.message.includes("_search"), "错误须指引 _search 用法");

  const dynamic = engine.execute({
    source: "finance.transactions",
    filters: [],
    groupBy: [],
    aggregations: [{
      id: "n",
      operation: "count",
      filters: [{ field: "note", operation: "contains", value: { type: "text", text: "麦当劳" } }],
    }],
    derivations: [],
    limit: 10,
    evidenceLimit: 10,
  }, SNAPSHOT);
  assert.equal(dynamic.status, "error");
  assert.equal(dynamic.error.code, "UNKNOWN_FIELD");
  assert.equal(dynamic.error.recoverable, true);
});

test("执行器：聚合+行明细混合查询→final result.evidence 回传 metric 与 rows 两类证据", async () => {
  const provider = makeProvider([
    agentJson("need_tools", {
      toolRequests: [
        {
          id: "t1",
          tool: "finance",
          query: "dynamic_query",
          parameters: {
            dynamicPlan: {
              source: "finance.transactions",
              filters: [],
              groupBy: [{ type: "field", field: "category" }],
              aggregations: [{ id: "cat_sum", operation: "sum", field: "amount", unit: "元" }],
              derivations: [],
              limit: 10,
              evidenceLimit: 10,
            },
          },
        },
        {
          id: "t2",
          tool: "snapshot_rows",
          query: "rows_sample",
          parameters: {
            source: "finance.transactions",
            filters: [{ field: "category", operation: "equal", value: { text: "音乐" } }],
            sortBy: "amount",
            sortDirection: "descending",
            limit: 3,
          },
        },
      ],
    }),
    agentJson("final_claims", {
      // 正文提到行内明细金额（3316）→ 按 AI02-A 白名单契约须同时挂行证据
      // （rows-* 事件原文含 3316），聚合断言挂 metric 事件——引用对了才保留。
      claims: [{
        summary: "音乐 3436 元",
        displayText: "音乐类支出 3436 元，其中 3316 元是一笔「TIMA音乐盛典」购票",
        metricAssertions: [{
          metricKey: "dynamic.finance_transactions.cat_sum.__",
          value: 3436,
          baselineValue: null,
          unit: "元",
          comparison: "音乐",
          evidenceIDs: [],
        }],
        evidenceIDs: ["dynamic-finance_transactions.cat_sum.__", "rows-finance_transactions-0"],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-note", question: "音乐分类的大额支出是什么" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(NOTE_SNAPSHOT) });

  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);

  const metrics = result.evidence.filter((e) => e.kind === "metric");
  const rows = result.evidence.filter((e) => e.kind === "rows");
  assert.ok(metrics.length > 0, "须回传聚合指标证据");
  assert.ok(metrics[0].metricKey.startsWith("dynamic."));
  assert.equal(metrics[0].dataset, "finance.transactions");
  const musicMetric = metrics.find((m) => m.group === "音乐");
  assert.ok(musicMetric, "音乐分组指标存在");
  assert.equal(musicMetric.value, 3436);
  assert.equal(musicMetric.formula, "sum(amount)");
  assert.equal(rows.length, 1, "须回传行样本证据");
  assert.equal(rows[0].dataset, "finance.transactions");
  assert.ok(rows[0].excerpts[0].includes("TIMA音乐盛典"), "行样本含备注原文");
});

test("insightMaxTokensFor: 长周期提到 8192，短周期与非周期维持原值", () => {
  // 长周期（月/季/自定义）：提到 ≥8192，思考模型 reasoning+正文共享预算不再截断
  assert.equal(insightMaxTokensFor("monthly", 4096), 8192);
  assert.equal(insightMaxTokensFor("quarterly", 4096), 8192);
  assert.equal(insightMaxTokensFor("custom", 4096), 8192);
  assert.equal(insightMaxTokensFor("monthly", 12288), 12288, "原值更大时保留原值");
  // 短周期与未知周期：维持 route 原值
  assert.equal(insightMaxTokensFor("daily", 4096), 4096);
  assert.equal(insightMaxTokensFor("weekly", 4096), 4096);
  assert.equal(insightMaxTokensFor(null, 4096), 4096);
  assert.equal(insightMaxTokensFor(undefined, 4096), 4096);
});

// —— 深度分析额度与取消（2026-09-07 体检 M3：云端轨道接入同池额度 + 取消检查点）——

function makeRecordingLedger({ allowed = true } = {}) {
  const calls = { reserve: [], commit: 0, release: 0 };
  return {
    calls,
    reserve(input) {
      calls.reserve.push(input);
      return allowed
        ? { allowed: true, subjectId: "s", tier: "free", quotaType: "deepAnalysis", actionId: "a", periodKey: "p" }
        : { allowed: false, reason: "quota_exceeded", userMessage: "今日深度分析额度已用完" };
    },
    commit() { calls.commit += 1; },
    release() { calls.release += 1; },
  };
}

test("deep_analysis：额度预订-提交（同池 deepAnalysis，actionId 幂等）", async () => {
  const provider = makeProvider([
    agentJson("final_claims", {
      claims: [{ displayText: "支出整体平稳", metricAssertions: [], evidenceIDs: [] }],
    }),
  ]);
  const quota = makeRecordingLedger();
  const pushes = [];
  const { store, executor } = makeExecutor(provider, {
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
    pushNotifier: { notifyTaskCompleted: async (deviceId, payload) => pushes.push(payload) },
  });
  const task = store.create({ deviceId: "device-da", question: "分析我的支出" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "completed");
  assert.equal(quota.calls.reserve.length, 1);
  assert.equal(quota.calls.reserve[0].quotaType, "deepAnalysis");
  assert.ok(quota.calls.reserve[0].actionId.startsWith("cloud-deep-analysis-"));
  assert.equal(quota.calls.commit, 1);
  assert.equal(quota.calls.release, 0);
  assert.equal(pushes.length, 1);
});

test("deep_analysis：额度拒绝→failed，不调模型，原因回传", async () => {
  const provider = makeProvider([]);
  const quota = makeRecordingLedger({ allowed: false });
  const { store, executor } = makeExecutor(provider, {
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
  });
  const task = store.create({ deviceId: "d", question: "分析我的支出" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "failed");
  assert.equal(provider.calls.length, 0, "额度不足不得调用模型");
  const row = store.getDecrypted(task.id, ["failureReason"]);
  assert.ok(row.failureReason.includes("额度"));
});

test("deep_analysis：中途取消（行已删除）→下一轮前停止，返回 cancelled，额度释放、无推送", async () => {
  let store;
  let task;
  let firstCall = true;
  const provider = {
    calls: 0,
    async complete() {
      this.calls += 1;
      if (firstCall) {
        firstCall = false;
        store.cancel(task.id); // 用户在第一轮执行期间取消：取消即整行删除
        return agentJson("need_tools", { toolRequests: [] });
      }
      return agentJson("final_claims", { claims: [] });
    },
  };
  const pushes = [];
  const quota = makeRecordingLedger();
  const made = makeExecutor(provider, {
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
    pushNotifier: { notifyTaskCompleted: async (deviceId, payload) => pushes.push(payload) },
  });
  store = made.store;
  task = store.create({ deviceId: "d", question: "分析我的支出" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await made.executor.run(task.id), "cancelled");
  assert.equal(provider.calls, 1, "取消后不得再调用模型");
  assert.equal(quota.calls.commit, 0);
  assert.equal(quota.calls.release, 1);
  assert.equal(pushes.length, 0, "已取消的任务不得收到完成推送");
});

test("deep_analysis：完成落库前被取消→cancelled，不提交额度、无推送", async () => {
  let store;
  let task;
  const provider = {
    calls: 0,
    async complete() {
      this.calls += 1;
      store.cancel(task.id); // 模型给出 final_claims 的同时用户取消
      return agentJson("final_claims", { claims: [] });
    },
  };
  const pushes = [];
  const quota = makeRecordingLedger();
  const made = makeExecutor(provider, {
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
    pushNotifier: { notifyTaskCompleted: async (deviceId, payload) => pushes.push(payload) },
  });
  store = made.store;
  task = store.create({ deviceId: "d", question: "分析我的支出" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await made.executor.run(task.id), "cancelled");
  assert.equal(pushes.length, 0);
  assert.equal(quota.calls.commit, 0);
  assert.equal(quota.calls.release, 1);
});

// —— 2026-09-19 P0 正确性门（深度分析提示词与证据链落地方案 任务1）——
// 三个实锤事故的失败先行测试：①「8月+9月查9月」混窗 ②空 claims 照样 completed
// ③数值/引用与工具 Ledger 错配。修复前这些用例必须红，修复后全绿。

const sec = (iso) => Math.floor(Date.parse(iso) / 1000);

const AUG_SEP_SNAPSHOT = {
  version: 1,
  generatedAt: "2026-09-20T00:00:00Z",
  historyDays: 180,
  datasets: {
    "finance.transactions": {
      fields: [
        { name: "date", type: "date" },
        { name: "category", type: "text" },
        { name: "amount", type: "number", unit: "元" },
      ],
      rows: [
        { id: "a1", occurredAt: "2026-08-05", date: "2026-08-05", category: "外卖", amount: -10 },
        { id: "s1", occurredAt: "2026-09-05", date: "2026-09-05", category: "外卖", amount: -20 },
        { id: "s2", occurredAt: "2026-09-15", date: "2026-09-15", category: "餐饮", amount: -30 },
        // 未来分期（越过快照截止 2026-09-20）：不得进入已发生的历史结论
        { id: "f1", occurredAt: "2026-10-01", date: "2026-10-01", category: "外卖", amount: -40 },
      ],
    },
  },
};

test("引擎 P0：九月问题只算九月（timeRange 过滤 + 按月分组不合并全窗口）", () => {
  const engine = createCloudAnalysisQueryEngine();
  const result = engine.execute({
    source: "finance.transactions",
    filters: [],
    timeRange: { label: "九月", start: sec("2026-09-01"), end: sec("2026-10-01") },
    groupBy: [{ type: "month" }],
    aggregations: [{ id: "total", operation: "sum", field: "amount", unit: "元" }],
    derivations: [],
  }, AUG_SEP_SNAPSHOT, { toolRequestID: "t", tool: "finance" });
  assert.equal(result.status, "success");
  // 只有 2026-09 桶（-20-30=-50）；八月与未来行都必须被排除
  assert.deepEqual(
    result.metrics.map((m) => [m.comparison, m.value]),
    [["2026-09", -50]],
  );
});

test("引擎 P0：请求窗口越过快照截止时截断，未来分期不进历史", () => {
  const engine = createCloudAnalysisQueryEngine();
  const result = engine.execute({
    source: "finance.transactions",
    filters: [],
    timeRange: { label: "八月至今后", start: sec("2026-08-01"), end: sec("2026-11-01") },
    groupBy: [{ type: "month" }],
    aggregations: [{ id: "total", operation: "sum", field: "amount", unit: "元" }],
    derivations: [],
  }, AUG_SEP_SNAPSHOT);
  assert.equal(result.status, "success");
  assert.deepEqual(
    result.metrics.map((m) => [m.comparison, m.value]),
    [["2026-08", -10], ["2026-09", -50]],
  );
});

test("引擎 P0：baseline 自动前移 + difference/percentageChange 确定性派生", () => {
  const engine = createCloudAnalysisQueryEngine();
  const result = engine.execute({
    source: "finance.transactions",
    filters: [],
    timeRange: { label: "九月", start: sec("2026-09-01"), end: sec("2026-10-01") },
    groupBy: [],
    aggregations: [{ id: "total", operation: "sum", field: "amount", unit: "元" }],
    derivations: [
      { id: "diff", operation: "difference", metricID: "total", unit: "元" },
      { id: "pct", operation: "percentageChange", metricID: "total", unit: "比例" },
    ],
  }, AUG_SEP_SNAPSHOT);
  assert.equal(result.status, "success");
  const byKey = Object.fromEntries(result.metrics.map((m) => [m.metricKey, m]));
  const total = byKey["dynamic.finance_transactions.total.all"];
  assert.equal(total.value, -50);
  // 对照窗=同长度前移（8月2日~9月1日，含 8-5 一笔 -10）
  assert.equal(total.baselineValue, -10);
  assert.equal(byKey["dynamic.finance_transactions.diff.all"].value, -40);
  // percentageChange v28 起值即百分数（×100），unit 强制 %：(-50 - -10)/|-10| = -400%
  assert.equal(byKey["dynamic.finance_transactions.pct.all"].value, -400);
  assert.equal(byKey["dynamic.finance_transactions.pct.all"].unit, "%");
});

test("引擎 P0：perDay 按自然日数均摊（30 天窗口 2 笔 → 0.0667）", () => {
  const engine = createCloudAnalysisQueryEngine();
  const result = engine.execute({
    source: "finance.transactions",
    filters: [],
    timeRange: { label: "九月", start: sec("2026-09-01"), end: sec("2026-10-01") },
    groupBy: [],
    aggregations: [{ id: "n", operation: "count" }],
    derivations: [{ id: "daily", operation: "perDay", metricID: "n", unit: "笔" }],
  }, AUG_SEP_SNAPSHOT);
  const byKey = Object.fromEntries(result.metrics.map((m) => [m.metricKey, m]));
  assert.equal(byKey["dynamic.finance_transactions.daily.all"].value, 0.0667);
});

test("引擎 P0：时间窗内无数据时空结论可解释（含窗口诊断信息）", () => {
  const engine = createCloudAnalysisQueryEngine();
  const result = engine.execute({
    source: "finance.transactions",
    filters: [],
    timeRange: { label: "七月", start: sec("2026-07-01"), end: sec("2026-08-01") },
    groupBy: [],
    aggregations: [{ id: "total", operation: "sum", field: "amount", unit: "元" }],
    derivations: [],
  }, AUG_SEP_SNAPSHOT);
  assert.equal(result.status, "empty");
  assert.ok(result.warnings[0].message.includes("2026-07-01"), "空结论说明时间窗");
  assert.ok(result.warnings[0].message.includes("共 4 行"), "空结论说明数据集规模");
});

test("目录与空结论：截断元数据 totalRows/coveredFrom 如实呈现（体检 E19）", async () => {
  // 此前目录 rows=N 与空结论「数据集共 N 行」都取截断后的 provided 数：iOS 快照
  // 2000 行上限截断时，模型把截断明细当全量，年度/高记录量总额被低估。
  // 现在快照带 totalRows/coveredFrom 时如实声明；非截断数据集格式不变。
  const { buildCloudToolCatalog } = await import("../src/agent/cloudAnalysisQueryEngine.js");
  const truncated = {
    version: 1,
    generatedAt: "2026-10-01T00:00:00Z",
    historyDays: 365,
    datasets: {
      "finance.transactions": {
        fields: [
          { name: "date", type: "date" },
          { name: "amount", type: "number", unit: "元" },
        ],
        rows: [
          { date: "2026-09-01", amount: -100 },
          { date: "2026-09-02", amount: -200 },
        ],
        totalRows: 3500,
        coveredFrom: "2025-10-04",
      },
    },
  };
  const catalog = buildCloudToolCatalog(truncated);
  assert.ok(catalog.includes("rows=2/3500"), "目录呈现截断前总量");
  assert.ok(catalog.includes("快照截断"), "目录声明明细非全量");
  assert.ok(catalog.includes("coveredFrom=2025-10-04"), "目录呈现覆盖起点");
  const plain = buildCloudToolCatalog(NOTE_SNAPSHOT);
  assert.ok(plain.includes("rows=3 "), "非截断数据集目录格式不变");

  const engine = createCloudAnalysisQueryEngine();
  const empty = engine.execute({
    source: "finance.transactions",
    filters: [],
    groupBy: [],
    aggregations: [{ id: "total", operation: "sum", field: "amount", unit: "元" }],
    derivations: [],
    timeRange: { start: sec("2026-01-01"), end: sec("2026-02-01") },
  }, truncated);
  assert.equal(empty.status, "empty");
  const message = empty.warnings[0].message;
  assert.ok(message.includes("共 3500 行"), "空结论说明截断前总量");
  assert.ok(message.includes("快照仅提供 2 行"), "空结论注明快照实际提供的行数");
});

test("交付核验：空 claims 修复一轮仍空 → 诚实 failed（不包装成完成）", async () => {
  const provider = makeProvider([
    agentJson("final_claims", { claims: [] }),
    agentJson("final_claims", { claims: [] }),
  ]);
  const quota = makeRecordingLedger();
  const pushes = [];
  const { store, executor } = makeExecutor(provider, {
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
    pushNotifier: { notifyTaskCompleted: async () => pushes.push(1) },
  });
  const task = store.create({ deviceId: "d-empty", question: "分析我的支出" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "failed");
  // 一次原始 + 一次核验修复轮，之后诚实失败
  assert.equal(provider.calls.length, 2);
  assert.equal(quota.calls.commit, 0);
  assert.equal(quota.calls.release, 1);
  assert.equal(pushes.length, 0, "未交付不得推「分析完成」");
  const failure = store.getDecrypted(task.id, ["failureReason"]).failureReason;
  assert.ok(failure.includes("可核验"), `失败原因须诚实可解释，实际：${failure}`);
});

test("交付核验：断言对账失败 → 正文数字同撤回进修复轮，改正后 completed（体检 R03 翻转）", async () => {
  // 2026-10-04 体检 AI02-A/B：此前断言 -999 对账失败只剥离断言，正文「999 元」
  // 因合法引用照常交付（R03 实锤：真实 -319 编成 999 还 completed）。现在正文
  // 数字必须与工具结果一致，对不上整条撤回进修复轮；修复轮改正（319 与
  // ledger 一致）则正常交付——收紧不误杀正确答案。
  const toolRequest = {
    id: "t1",
    tool: "finance",
    query: "dynamic_query",
    parameters: {
      dynamicPlan: {
        source: "finance.transactions",
        filters: [],
        groupBy: [],
        aggregations: [{ id: "total", operation: "sum", field: "amount", unit: "元" }],
        derivations: [],
      },
    },
  };
  const fabricated = () => agentJson("final_claims", {
    claims: [{
      displayText: "本月总支出 999 元",
      metricAssertions: [{
        metricKey: "dynamic.finance_transactions.total.all",
        value: -999,
        baselineValue: null,
        unit: "元",
        comparison: null,
        evidenceIDs: [],
      }],
      evidenceIDs: ["dynamic.finance_transactions.total.all"],
    }],
  });
  const corrected = agentJson("final_claims", {
    claims: [{
      displayText: "本月总支出 319 元",
      metricAssertions: [{
        metricKey: "dynamic.finance_transactions.total.all",
        value: -319,
        baselineValue: null,
        unit: "元",
        comparison: null,
        evidenceIDs: [],
      }],
      evidenceIDs: ["dynamic.finance_transactions.total.all"],
    }],
  });
  const provider = makeProvider([
    agentJson("need_tools", { toolRequests: [toolRequest] }),
    fabricated(),
    corrected,
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-mismatch", question: "本月花了多少" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "completed");
  // 一轮工具 + 一轮编造 + 一轮修复
  assert.equal(provider.calls.length, 3);
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.claims.length, 1, "修复后的 claim 正常交付");
  assert.equal(result.claims[0].metricAssertions.length, 1, "对账一致的断言保留");
  assert.ok(result.claims[0].displayText.includes("319"), "正文金额与工具结果一致");
  assert.ok(!result.warnings.some((w) => w.startsWith("METRIC_MISMATCH")), "修复轮后不再有对账失败警告");
});

// —— 派生数字放行（2026-11-09 恩格尔系数事故）：比例/系数类答案的数字本身
// 不在台账里（台账只有底数），原规则必然整条撤回→诚实失败。见 verifyDelivery
// derivedNumberAllowed。以下四例同时锁定「放行边界」：底数必须已核，编错的
// 比例照样毙（999/9999/99999 系列防编数用例在下方各自独立锁定空台账场景）。

function engelToolRequest() {
  return {
    id: "t1",
    tool: "finance",
    query: "dynamic_query",
    parameters: {
      dynamicPlan: {
        source: "finance.transactions",
        filters: [],
        groupBy: [],
        aggregations: [
          { id: "food", operation: "sum", field: "amount", unit: "元", filters: [{ field: "category", operation: "equal", value: { type: "text", text: "餐饮" } }] },
          { id: "total", operation: "sum", field: "amount", unit: "元" },
        ],
        derivations: [],
      },
    },
  };
}
// 快照口径：餐饮 -32-42-28=-102，总支出 -319；102/319≈31.98%
const ENGEL_METRIC_ASSERTIONS = [
  { metricKey: "dynamic.finance_transactions.food.all", value: -102, baselineValue: null, unit: "元", comparison: null, evidenceIDs: [] },
  { metricKey: "dynamic.finance_transactions.total.all", value: -319, baselineValue: null, unit: "元", comparison: null, evidenceIDs: [] },
];

test("交付核验派生放行：正文写出两个已核底数 → 恩格尔系数百分比不再误杀", async () => {
  const provider = makeProvider([
    agentJson("need_tools", { toolRequests: [engelToolRequest()] }),
    agentJson("final_claims", {
      claims: [{
        summary: "近一年食品支出 102 元 / 总支出 319 元，恩格尔系数约 32.0%",
        displayText: "近一年食品支出 102 元，总支出 319 元，恩格尔系数约 32.0%",
        metricAssertions: ENGEL_METRIC_ASSERTIONS,
        evidenceIDs: ["dynamic-finance_transactions.food.all", "dynamic-finance_transactions.total.all"],
        type: "observation",
        confidence: 0.9,
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-engel-ok", question: "算一下历史近一年的恩格尔系数" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "completed");
  assert.equal(provider.calls.length, 2, "两个底数已核：一次过核验，不进修复轮");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.claims.length, 1, "含正确派生比例的 claim 必须交付");
  assert.ok(result.claims[0].displayText.includes("32.0"));
  assert.ok(!result.warnings.some((w) => w.startsWith("CLAIM_NUMBERS_UNVERIFIED")), "派生比例不再是未核验数字");
});

test("交付核验派生放行：比例无底数且断言不足 → 先撤回，修复轮写出底数后 completed", async () => {
  // 只挂了一个底数断言、正文只给比例：单操作数派生不出 → 撤回进修复轮；
  // 修复轮教学（写出两个工具查得底数）被采纳后交付——修复轮反馈是根治闭环的一半
  const provider = makeProvider([
    agentJson("need_tools", { toolRequests: [engelToolRequest()] }),
    agentJson("final_claims", {
      claims: [{
        displayText: "恩格尔系数约 32%",
        metricAssertions: [ENGEL_METRIC_ASSERTIONS[0]],
        evidenceIDs: ["dynamic-finance_transactions.food.all"],
      }],
    }),
    agentJson("final_claims", {
      claims: [{
        displayText: "近一年食品支出 102 元 / 总支出 319 元，恩格尔系数约 32%",
        metricAssertions: ENGEL_METRIC_ASSERTIONS,
        evidenceIDs: ["dynamic-finance_transactions.food.all", "dynamic-finance_transactions.total.all"],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-engel-repair", question: "算一下恩格尔系数" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "completed");
  assert.equal(provider.calls.length, 3, "原始 + 修复轮各一次");
  const repairTurn = provider.calls[2].messages.find((m) => m.role === "user" && m.content.includes("派生"));
  assert.ok(repairTurn, "修复轮反馈必须教派生数字的正确写法（derivations 或两个底数）");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.claims.length, 1, "修复轮写出底数后必须交付");
});

test("交付核验派生放行：底数真实但比例编错（102/319 写 55%）→ 仍撤回，修复轮不改 → 诚实 failed", async () => {
  const badEngel = () => agentJson("final_claims", {
    claims: [{
      displayText: "食品支出 102 元 / 总支出 319 元，恩格尔系数约 55%",
      metricAssertions: ENGEL_METRIC_ASSERTIONS,
      evidenceIDs: ["dynamic-finance_transactions.food.all", "dynamic.finance_transactions.total.all"],
    }],
  });
  const provider = makeProvider([
    agentJson("need_tools", { toolRequests: [engelToolRequest()] }),
    badEngel(),
    badEngel(),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-engel-fake", question: "恩格尔系数" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "failed");
  const failure = store.getDecrypted(task.id, ["failureReason"]).failureReason;
  assert.ok(failure.includes("可核验"), `编错比例不得借派生放行交付，实际：${failure}`);
});

test("交付核验派生放行：差值形式（总支出比餐饮多 217 元）→ 由两个已核底数算出 → 交付", async () => {
  const provider = makeProvider([
    agentJson("need_tools", { toolRequests: [engelToolRequest()] }),
    agentJson("final_claims", {
      claims: [{
        displayText: "总支出 319 元，比餐饮 102 元多花 217 元",
        metricAssertions: ENGEL_METRIC_ASSERTIONS,
        evidenceIDs: ["dynamic-finance_transactions.food.all", "dynamic-finance_transactions.total.all"],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-engel-diff", question: "支出结构差多少" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.claims.length, 1, "已核底数的差值必须交付");
});

// —— 口径对账通用化（2026-11-09 恩格尔后续）：问句窗口超出数据实际覆盖时，
// 引擎信封携带 coverage 缺口、开局注入事实通知、结果载荷如实记录——结论
// 必须按真实覆盖口径表述，不再把半年数冒充一年数。全数据集生效，无特判。

function windowedToolRequest(startSec, endSec) {
  return {
    id: "t1",
    tool: "finance",
    query: "dynamic_query",
    parameters: {
      dynamicPlan: {
        source: "finance.transactions",
        filters: [],
        groupBy: [],
        aggregations: [{ id: "total", operation: "sum", field: "amount", unit: "元" }],
        derivations: [],
        timeRange: { label: "问句窗口", start: startSec, end: endSec },
      },
    },
  };
}

test("口径对账：查询窗口实质早于数据起点 → coverage.shortfall=true 且 note 写明实际覆盖段", async () => {
  // 数据行 2026-08-01~05；查询窗 2026-01-01~12-31：缺口 212 天 > 宽限 → 必须标缺口
  const provider = makeProvider([
    agentJson("need_tools", { toolRequests: [windowedToolRequest(1767225600, 1798761600)] }),
    agentJson("final_claims", {
      claims: [{
        displayText: "数据自 2026-08-01 起，该段总支出 319 元",
        metricAssertions: [{ metricKey: "dynamic.finance_transactions.total.all", value: -319, baselineValue: null, unit: "元", comparison: null, evidenceIDs: [] }],
        evidenceIDs: ["dynamic-finance_transactions.total.all"],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-coverage-gap", question: "算一下近一年" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });
  assert.equal(await executor.run(task.id), "completed");

  const toolTurn = provider.calls[1].messages.find((m) => m.content?.startsWith("toolResults:"));
  const coverage = JSON.parse(toolTurn.content.slice("toolResults: ".length))[0].coverage;
  assert.ok(coverage, "聚合结果必须携带 coverage");
  assert.equal(coverage.shortfall, true, "缺口实质：shortfall 必须为真");
  assert.ok(coverage.note.includes("2026-08-01"), `note 必须写明数据实际覆盖起点，实际：${coverage.note}`);
  // 诚实表述（自 X 起 + 覆盖段金额）必须过核验交付
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.claims.length, 1, "如实口径表述必须交付");
});

test("口径对账：窗口在数据覆盖内（缺口 4 天 < 宽限）→ coverage 如实回填但不标缺口", async () => {
  // 查询窗 2026-07-28 起：缺口 4 天，宽限 max(3天, 窗口 5%)≈7.8 天 → 不触发
  const provider = makeProvider([
    agentJson("need_tools", { toolRequests: [windowedToolRequest(1785168000, 1798761600)] }),
    agentJson("final_claims", {
      claims: [{
        displayText: "该段总支出 319 元",
        metricAssertions: [{ metricKey: "dynamic.finance_transactions.total.all", value: -319, baselineValue: null, unit: "元", comparison: null, evidenceIDs: [] }],
        evidenceIDs: ["dynamic-finance_transactions.total.all"],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-coverage-ok", question: "近四个月" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });
  assert.equal(await executor.run(task.id), "completed");

  const toolTurn = provider.calls[1].messages.find((m) => m.content?.startsWith("toolResults:"));
  const coverage = JSON.parse(toolTurn.content.slice("toolResults: ".length))[0].coverage;
  assert.ok(coverage, "coverage 始终携带实际覆盖区间");
  assert.equal(coverage.shortfall, false, "噪声级缺口不得触发");
  assert.equal(coverage.note, null);
});

test("口径对账：问句窗口超出数据 → 开局注入 window_coverage_notice + 结果载荷记录缺口", async () => {
  const snapshotWithTask = {
    ...SNAPSHOT,
    answerTask: {
      scenarioID: "",
      userQuestion: "算一下历史近一年的恩格尔系数",
      questionKind: "general",
      primaryTimeRange: { label: "近1年", start: 1767225600, end: 1798761600 },
    },
  };
  const provider = makeProvider([
    agentJson("need_tools", {
      toolRequests: [{
        ...engelToolRequest(),
        parameters: {
          ...engelToolRequest().parameters,
          dynamicPlan: {
            ...engelToolRequest().parameters.dynamicPlan,
            timeRange: { label: "近1年", start: 1767225600, end: 1798761600 },
          },
        },
      }],
    }),
    agentJson("final_claims", {
      claims: [{
        displayText: "数据自 2026-08-01 起：该段食品占比约 32%（食品 102 元 / 总支出 319 元）",
        metricAssertions: ENGEL_METRIC_ASSERTIONS,
        evidenceIDs: ["dynamic-finance_transactions.food.all", "dynamic-finance_transactions.total.all"],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-coverage-notice", question: "算一下历史近一年的恩格尔系数" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(snapshotWithTask) });
  assert.equal(await executor.run(task.id), "completed");

  // 开局通知：第一轮 system 里就声明数据覆盖事实，不依赖模型自己发现
  const systemContent = provider.calls[0].messages.find((m) => m.role === "system").content;
  assert.ok(systemContent.includes("<window_coverage_notice>"), "开局通知必须注入");
  assert.ok(systemContent.includes("finance.transactions"), "通知点名具体数据集");
  assert.ok(systemContent.includes("2026-08-01"), "通知写明数据实际起点");
  // 结果载荷：客户端可见的确定性事实（iOS DatasetCoverage 解码忽略未知字段，向后兼容）
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  const dsCoverage = result.snapshotCoverage["finance.transactions"];
  assert.equal(dsCoverage.questionStart, "2026-01-01");
  assert.ok(dsCoverage.windowShortfallDays >= 200, `缺口天数必须如实记录，实际：${dsCoverage.windowShortfallDays}`);
  assert.equal(result.claims.length, 1, "诚实口径 + 派生比例组合必须交付");
});

test("口径对账：问句窗口在数据内 → 不注入开局通知（零提示词开销）", async () => {
  const snapshotWithTask = {
    ...SNAPSHOT,
    answerTask: {
      scenarioID: "",
      userQuestion: "最近一周花了多少",
      questionKind: "fact",
      primaryTimeRange: { label: "近7天", start: 1785196800, end: 1798761600 },
    },
  };
  const provider = makeProvider([
    agentJson("final_claims", {
      claims: [{
        displayText: "本周账务记录若干，无异常口径问题",
        metricAssertions: [],
        evidenceIDs: ["finance.transactions#0"],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-coverage-none", question: "最近一周花了多少" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(snapshotWithTask) });
  assert.equal(await executor.run(task.id), "completed");

  const systemContent = provider.calls[0].messages.find((m) => m.role === "system").content;
  assert.ok(!systemContent.includes("<window_coverage_notice>"), "无缺口时不得注入通知");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.snapshotCoverage["finance.transactions"].windowShortfallDays, null);
});

// —— oneOf 协议对齐（2026-11-09 恩格尔二连事故根因）：引擎支持多值匹配但
// 校验器不认其值形状 → 模型按正确语义写必被判 invalid_json 且重发无原因
// → 12 轮烧完。三件套：oneOf 值合法化、重发带具体错误、个位数百分比入核验。

test("oneOf 多值过滤：校验器与引擎对齐 → 集合过滤查询+结论全链交付", async () => {
  const provider = makeProvider([
    agentJson("need_tools", {
      toolRequests: [{
        id: "t1",
        tool: "finance",
        query: "dynamic_query",
        parameters: {
          dynamicPlan: {
            source: "finance.transactions",
            filters: [],
            groupBy: [],
            aggregations: [{
              id: "mixed",
              operation: "sum",
              field: "amount",
              unit: "元",
              filters: [{ field: "category", operation: "oneOf", value: { oneOf: [{ type: "text", text: "餐饮" }, { type: "text", text: "交通" }] } }],
            }],
            derivations: [],
          },
        },
      }],
    }),
    agentJson("final_claims", {
      claims: [{
        displayText: "餐饮与交通合计 120 元",
        metricAssertions: [{ metricKey: "dynamic.finance_transactions.mixed.all", value: -120, baselineValue: null, unit: "元", comparison: null, evidenceIDs: [] }],
        evidenceIDs: ["dynamic-finance_transactions.mixed.all"],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-oneof", question: "餐饮加交通花了多少" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "completed", "oneOf 查询不得再被判 invalid_json");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.claims.length, 1, "oneOf 聚合结论必须交付");
});

test("invalid_json 重发必须携带具体错误原因（模型自我纠正的前提）", async () => {
  const provider = makeProvider([
    '{"status":"bogus","reasoning":"r"}',
    agentJson("final_claims", {
      claims: [{
        displayText: "本月餐饮支出多发生在工作日",
        metricAssertions: [],
        evidenceIDs: ["finance.transactions#0"],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-invalid-feedback", question: "q" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });
  assert.equal(await executor.run(task.id), "completed");
  const resend = provider.calls[1].messages.find((m) => m.role === "user" && m.content.includes("具体错误"));
  assert.ok(resend, "重发消息必须包含具体错误原因");
  assert.ok(resend.content.includes("status"), "原因须指向具体字段");
});

test("个位数百分比入核验：正确小比例放行（派生），编造小比例撤回", async () => {
  // 正例：交通 18 / 总 319 → 5.6%，由两个已核底数派生 → 交付
  const okProvider = makeProvider([
    agentJson("need_tools", {
      toolRequests: [{
        id: "t1",
        tool: "finance",
        query: "dynamic_query",
        parameters: {
          dynamicPlan: {
            source: "finance.transactions",
            filters: [],
            groupBy: [],
            aggregations: [
              { id: "traffic", operation: "sum", field: "amount", unit: "元", filters: [{ field: "category", operation: "equal", value: { type: "text", text: "交通" } }] },
              { id: "total", operation: "sum", field: "amount", unit: "元" },
            ],
            derivations: [],
          },
        },
      }],
    }),
    agentJson("final_claims", {
      claims: [{
        displayText: "交通支出 18 元 / 总支出 319 元，占比约 5.6%",
        metricAssertions: [
          { metricKey: "dynamic.finance_transactions.traffic.all", value: -18, baselineValue: null, unit: "元", comparison: null, evidenceIDs: [] },
          { metricKey: "dynamic.finance_transactions.total.all", value: -319, baselineValue: null, unit: "元", comparison: null, evidenceIDs: [] },
        ],
        evidenceIDs: ["dynamic-finance_transactions.traffic.all", "dynamic-finance_transactions.total.all"],
      }],
    }),
  ]);
  const okExecutor = makeExecutor(okProvider);
  const okTask = okExecutor.store.create({ deviceId: "d-pct-ok", question: "交通占比" });
  okExecutor.store.attachSnapshot({ id: okTask.id, snapshot: JSON.stringify(SNAPSHOT) });
  assert.equal(await okExecutor.executor.run(okTask.id), "completed");
  const okResult = JSON.parse(okExecutor.store.getDecrypted(okTask.id, ["result"]).result);
  assert.equal(okResult.claims.length, 1, "真实的个位数百分比必须交付");

  // 反例：底数全部已核，但「5.3%」与底数对不上（102/319≈32%）→ 个位数百分比
  // 不再免检 → 撤回；修复轮仍编 → 诚实 failed
  const badPct = () => agentJson("final_claims", {
    claims: [{
      displayText: "食品占总支出 319 元的 5.3%",
      metricAssertions: [
        { metricKey: "dynamic.finance_transactions.traffic.all", value: -319, baselineValue: null, unit: "元", comparison: null, evidenceIDs: [] },
        { metricKey: "dynamic.finance_transactions.total.all", value: -319, baselineValue: null, unit: "元", comparison: null, evidenceIDs: [] },
      ],
      evidenceIDs: [],
    }],
  });
  const badProvider = makeProvider([
    agentJson("need_tools", {
      toolRequests: [{
        id: "t1",
        tool: "finance",
        query: "dynamic_query",
        parameters: {
          dynamicPlan: {
            source: "finance.transactions",
            filters: [],
            groupBy: [],
            aggregations: [{ id: "traffic", operation: "sum", field: "amount", unit: "元" }, { id: "total", operation: "sum", field: "amount", unit: "元" }],
            derivations: [],
          },
        },
      }],
    }),
    badPct(),
    badPct(),
  ]);
  const badExecutor = makeExecutor(badProvider);
  const badTask = badExecutor.store.create({ deviceId: "d-pct-bad", question: "占比" });
  badExecutor.store.attachSnapshot({ id: badTask.id, snapshot: JSON.stringify(SNAPSHOT) });
  assert.equal(await badExecutor.executor.run(badTask.id), "failed", "编造的个位数百分比不得再免检交付");
});

test("交付核验 R03：断言对不上且修复轮仍编造 → 诚实 failed（不再剥断言留正文）", async () => {
  const toolRequest = {
    id: "t1",
    tool: "finance",
    query: "dynamic_query",
    parameters: {
      dynamicPlan: {
        source: "finance.transactions",
        filters: [],
        groupBy: [],
        aggregations: [{ id: "total", operation: "sum", field: "amount", unit: "元" }],
        derivations: [],
      },
    },
  };
  const fabricated = () => agentJson("final_claims", {
    claims: [{
      displayText: "本月总支出 999 元",
      metricAssertions: [{
        metricKey: "dynamic.finance_transactions.total.all",
        value: -999,
        baselineValue: null,
        unit: "元",
        comparison: null,
        evidenceIDs: [],
      }],
      evidenceIDs: ["dynamic.finance_transactions.total.all"],
    }],
  });
  const provider = makeProvider([
    agentJson("need_tools", { toolRequests: [toolRequest] }),
    fabricated(),
    fabricated(),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-mismatch-stubborn", question: "本月花了多少" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "failed");
  assert.equal(provider.calls.length, 3, "原始 + 修复轮各一次");
  const failure = store.getDecrypted(task.id, ["failureReason"]).failureReason;
  assert.ok(failure.includes("可核验"), `失败原因须诚实可解释，实际：${failure}`);
});

test("交付核验 R02：合法引用护不住编造金额 → 撤回，修复轮仍编 → 诚实 failed", async () => {
  // 体检 R02 实锤：查出真实总额 -319，正文写「最近总支出 9999 元」，只挂一条
  // 合法引用（无断言）——修复前引用存在即可让编造金额照常 completed 交付。
  const toolRequest = {
    id: "t1",
    tool: "finance",
    query: "dynamic_query",
    parameters: {
      dynamicPlan: {
        source: "finance.transactions",
        filters: [],
        groupBy: [],
        aggregations: [{ id: "total", operation: "sum", field: "amount", unit: "元" }],
        derivations: [],
      },
    },
  };
  const fabricated = () => agentJson("final_claims", {
    claims: [{
      displayText: "最近总支出 9999 元",
      metricAssertions: [],
      evidenceIDs: ["dynamic.finance_transactions.total.all"],
    }],
  });
  const provider = makeProvider([
    agentJson("need_tools", { toolRequests: [toolRequest] }),
    fabricated(),
    fabricated(),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-cited-fabrication", question: "最近花了多少" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "failed");
  const failure = store.getDecrypted(task.id, ["failureReason"]).failureReason;
  assert.ok(failure.includes("可核验"), `编造金额不得借合法引用交付，实际：${failure}`);
});

test("交付核验 R01：空台账定性规律 → 撤回，修复轮仍编 → 诚实 failed（NO_TOOL_EVIDENCE 不再放行）", async () => {
  // 体检 R01 实锤：空数据下「支出以餐饮外卖为主」这类无证据定性判断，修复前
  // 仅记 NO_TOOL_EVIDENCE 警告即 completed。现在无任何指标入账时定性规律一律
  // 撤回；诚实说明「记录不足/无法判断」的 claim 不受影响（见下个用例）。
  const fabricated = () => agentJson("final_claims", {
    claims: [{
      id: "c1",
      type: "observation",
      summary: "支出以餐饮外卖为主",
      displayText: "支出以餐饮外卖为主",
      metricAssertions: [],
      evidenceIDs: [],
    }],
  });
  const provider = makeProvider([fabricated(), fabricated()]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-qualitative", question: "最近的钱主要花在哪" });
  store.attachSnapshot({
    id: task.id,
    snapshot: JSON.stringify({
      version: 1,
      generatedAt: "2026-10-04T00:00:00Z",
      historyDays: 180,
      datasets: {},
    }),
  });

  assert.equal(await executor.run(task.id), "failed");
  assert.equal(provider.calls.length, 2, "原始 + 修复轮各一次");
  const failure = store.getDecrypted(task.id, ["failureReason"]).failureReason;
  assert.ok(failure.includes("可核验"), `无数据支持的定性规律不得交付，实际：${failure}`);
});

test("交付核验：空台账诚实说明与行证据单笔金额不误杀（AI02-A/C 收紧边界）", async () => {
  // 空台账 + 诚实降级表述（无数字、无定性规律）→ 正常交付，不因收紧被拦。
  const honestProvider = makeProvider([
    agentJson("final_claims", {
      claims: [{
        id: "c1",
        type: "observation",
        summary: "目前记录不足，无法判断支出结构，建议先记录几笔",
        displayText: "目前记录不足，无法判断支出结构，建议先记录几笔",
        metricAssertions: [],
        evidenceIDs: [],
      }],
    }),
  ]);
  const honest = makeExecutor(honestProvider);
  const honestTask = honest.store.create({ deviceId: "d-honest", question: "最近的钱主要花在哪" });
  honest.store.attachSnapshot({
    id: honestTask.id,
    snapshot: JSON.stringify({
      version: 1,
      generatedAt: "2026-10-04T00:00:00Z",
      historyDays: 180,
      datasets: {},
    }),
  });
  assert.equal(await honest.executor.run(honestTask.id), "completed");
  const honestResult = JSON.parse(honest.store.getDecrypted(honestTask.id, ["result"]).result);
  assert.equal(honestResult.claims.length, 1, "诚实降级 claim 正常交付");

  // 行证据的单笔金额：claim 引用 snapshot_rows 取样行，正文里的单笔金额
  // （-199，不在聚合 ledger 里）由证据原文支持 → 保留，不误杀。
  const rowsProvider = makeProvider([
    agentJson("need_tools", {
      toolRequests: [{
        id: "t1",
        tool: "snapshot_rows",
        query: "rows_sample",
        parameters: { source: "finance.transactions", filters: [], sortBy: "amount", sortDirection: "ascending", limit: 5 },
      }],
    }),
    agentJson("final_claims", {
      claims: [{
        displayText: "最大的一笔是京东购物 199 元",
        metricAssertions: [],
        evidenceIDs: ["rows-finance_transactions-0"],
      }],
    }),
  ]);
  const rows = makeExecutor(rowsProvider);
  const rowsTask = rows.store.create({ deviceId: "d-rows", question: "最大一笔花销" });
  rows.store.attachSnapshot({ id: rowsTask.id, snapshot: JSON.stringify(SNAPSHOT) });
  assert.equal(await rows.executor.run(rowsTask.id), "completed");
  const rowsResult = JSON.parse(rows.store.getDecrypted(rowsTask.id, ["result"]).result);
  assert.equal(rowsResult.claims.length, 1, "行证据支持的单笔金额保留");
  assert.ok(rowsResult.claims[0].displayText.includes("199"));
});

test("交付核验 S02：空台账编造数字结论 → 剥离后诚实 failed（体检 2026-10-04 合成复现回归）", async () => {
  // 体检 E02 场景：空快照 + 模型不调工具直接 final_claims「本月支出 99999 元」——
  // 修复前该结论以 completed 交付（仅 NO_TOOL_EVIDENCE 警告，客户端照常呈现）；
  // 修复后数字 claim 无断言/引用一律剥离，修复轮仍编造则诚实失败，
  // 无证据数字不再能冒充事实。注意：正常如实回答「记录不足」的定性 observation
  // （无数字）不受影响，仍可交付。
  const fabricated = () => agentJson("final_claims", {
    claims: [{
      id: "c1",
      type: "observation",
      summary: "本月支出 99999 元",
      displayText: "本月支出 99999 元",
      metricAssertions: [],
      evidenceIDs: [],
    }],
  });
  const provider = makeProvider([fabricated(), fabricated()]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-no-evidence", question: "本月支出多少" });
  store.attachSnapshot({
    id: task.id,
    snapshot: JSON.stringify({
      version: 1,
      generatedAt: "2026-10-04T00:00:00Z",
      historyDays: 180,
      datasets: {},
    }),
  });

  assert.equal(await executor.run(task.id), "failed");
  const failure = store.getDecrypted(task.id, ["failureReason"]).failureReason;
  assert.ok(failure.includes("可核验"), `失败原因须诚实可解释，实际：${failure}`);
});

test("交付核验：narrativeSummary 出现 Ledger 不支持的数字 → 清空该字段（iOS 有回退不丢事实）", async () => {
  const provider = makeProvider([
    agentJson("need_tools", {
      toolRequests: [{
        id: "t1",
        tool: "finance",
        query: "dynamic_query",
        parameters: {
          dynamicPlan: {
            source: "finance.transactions",
            filters: [],
            groupBy: [],
            aggregations: [{ id: "total", operation: "sum", field: "amount", unit: "元" }],
            derivations: [],
          },
        },
      }],
    }),
    agentJson("final_claims", {
      narrativeSummary: "这个月总支出 880 元，主要集中在餐饮。",
      claims: [{
        displayText: "本月总支出 319 元",
        metricAssertions: [{
          metricKey: "dynamic.finance_transactions.total.all",
          value: -319,
          baselineValue: null,
          unit: "元",
          comparison: null,
          evidenceIDs: [],
        }],
        evidenceIDs: ["dynamic-finance_transactions.total.all"],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-narrative", question: "本月花了多少" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.narrativeSummary, null, "编数叙事必须清空");
  assert.ok(result.warnings.some((w) => w.startsWith("NARRATIVE_INCONSISTENT")));
  // claim 本体数字与断言一致，保留
  assert.equal(result.claims.length, 1);
  assert.equal(result.claims[0].metricAssertions.length, 1);
});

test("冻结任务：快照带 answerTask 时注入场景/范围/清单；旧客户端退化为保守默认", async () => {
  const rangeStart = sec("2026-08-20");
  const rangeEnd = sec("2026-09-19");
  const taskSnapshot = {
    ...AUG_SEP_SNAPSHOT,
    answerTask: {
      scenarioID: "finance",
      userQuestion: "最近的钱主要花在了哪里？",
      questionKind: "diagnosis",
      primaryTimeRange: { label: "最近30天", start: rangeStart, end: rangeEnd },
      answerChecklist: ["总支出与结构", "大额支出归因"],
    },
  };
  const provider = makeProvider([
    agentJson("final_claims", {
      // 诚实降级表述：本用例聚焦冻结任务注入；无数据支持的定性规律结论
      // （2026-10-04 体检 R01 起）会被交付核验撤回，不再作为本用例载荷。
      claims: [{ displayText: "记录不足，暂时无法判断支出结构", metricAssertions: [], evidenceIDs: [] }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-task", question: "最近的钱主要花在了哪里？" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(taskSnapshot) });

  assert.equal(await executor.run(task.id), "completed");
  const systemPrompt = provider.calls[0].messages[0].content;
  assert.ok(systemPrompt.includes("本轮冻结任务"), "system prompt 须含冻结任务段");
  assert.ok(systemPrompt.includes("场景：finance"));
  assert.ok(systemPrompt.includes("diagnosis"));
  assert.ok(systemPrompt.includes("最近30天"));
  assert.ok(systemPrompt.includes("总支出与结构"), "回答清单注入");
  assert.ok(systemPrompt.includes("快照窗口"), "目录须声明快照窗口与 Unix 秒");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.deepEqual(result.taskRange, { label: "最近30天", start: rangeStart, end: rangeEnd });
  assert.equal(result.snapshotCutoffAt, "2026-09-20T00:00:00Z");

  // 旧客户端：无 answerTask → 保守默认任务（问题原话 + 快照截止），行为不回归
  const legacyProvider = makeProvider([
    agentJson("final_claims", {
      claims: [{ displayText: "记录不足，暂时无法判断支出构成", metricAssertions: [], evidenceIDs: [] }],
    }),
  ]);
  const legacy = makeExecutor(legacyProvider);
  const legacyTask = legacy.store.create({ deviceId: "d-legacy", question: "分析我的支出" });
  legacy.store.attachSnapshot({ id: legacyTask.id, snapshot: JSON.stringify(AUG_SEP_SNAPSHOT) });
  assert.equal(await legacy.executor.run(legacyTask.id), "completed");
  const legacyPrompt = legacyProvider.calls[0].messages[0].content;
  assert.ok(legacyPrompt.includes("用户问题（原话）：分析我的支出"));
  assert.ok(!legacyPrompt.includes("场景："));
  const legacyResult = JSON.parse(legacy.store.getDecrypted(legacyTask.id, ["result"]).result);
  assert.equal(legacyResult.taskRange, null);
});

// —— 个人情境规划（context_plan）单轮生成（2026-09-09 方案 §5.3）——

test("context_plan：快照prompt→单轮生成→complete+阶段draftReady+chat池额度提交", async () => {
  const planJSON = JSON.stringify({
    goalSummary: "日本旅行准备",
    answerText: "出发前需要办签证、订机票。",
    items: [{ itemID: "i1", title: "核对护照有效期", kind: "task", basis: "generalKnowledge", sourceRefs: [], preconditions: [], relativeTiming: null, selected: false }],
    unknowns: [], dependencyEdges: [], usedContextRefs: [], planEffects: [],
    coverage: { readSources: [], missingScopes: [], externalFactsVerified: false },
  });
  const provider = makeProvider([planJSON]);
  const pushes = [];
  const quota = makeQuotaLedger();
  const { store, executor } = makeExecutor(provider, {
    contextPlanRoute: { provider: "fake", model: "planner-m", temperature: 0.3, maxTokens: 8000 },
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
    pushNotifier: { notifyTaskCompleted: async (deviceId, payload) => pushes.push({ deviceId, payload }) },
  });

  const task = store.create({ deviceId: "device-plan", question: "要去日本旅行，要提前做什么准备", taskType: "context_plan" });
  store.attachSnapshot({ id: task.id, snapshot: "规划prompt全文（iOS 检索后组装）" });

  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.kind, "context_plan");
  assert.equal(result.output, planJSON);

  // 阶段：cloudPlanning → draftReady，revision 服务端单调
  const row = store.get(task.id);
  assert.equal(row.stage, "draftReady");
  assert.ok(row.stage_revision >= 2, `阶段推进至少两次，实际 ${row.stage_revision}`);

  // 额度：chat 池提交且未释放
  assert.equal(quota.calls.commit, 1);
  assert.equal(quota.calls.release, 0);
  // 完成推送
  assert.equal(pushes.length, 1);
  assert.equal(pushes[0].payload.title, "个性化方案已就绪");
  // 完成即焚仍适用（问题与快照密文销毁）
  assert.ok(store.isDataDestroyed(task.id));

  // 模型调用：系统提示词为 personal_context_planning（含「个人情境规划器」标识），user=prompt 全文
  assert.equal(provider.calls.length, 1);
  assert.ok(provider.calls[0].messages[0].content.includes("个人情境规划器"), "必须走规划服务端提示词");
  assert.equal(provider.calls[0].messages[1].content, "规划prompt全文（iOS 检索后组装）");
});

test("context_plan：额度不足→failed+阶段failed（不调模型、不写draftReady）", async () => {
  const provider = makeProvider([]);
  const quota = makeQuotaLedger({ allowed: false });
  const { store, executor } = makeExecutor(provider, {
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
  });
  const task = store.create({ deviceId: "d", question: "搬家准备", taskType: "context_plan" });
  store.attachSnapshot({ id: task.id, snapshot: "prompt" });

  assert.equal(await executor.run(task.id), "failed");
  assert.equal(provider.calls.length, 0, "额度不足不得调用模型");
  const row = store.get(task.id);
  assert.equal(row.stage, "failed");
  assert.ok(row.stage_revision >= 1);
});

test("context_plan：生成失败→额度释放+阶段failed+即焚", async () => {
  const provider = makeProvider(["   "]); // 空白输出 → 抛错
  const quota = makeQuotaLedger();
  const { store, executor } = makeExecutor(provider, {
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
  });
  const task = store.create({ deviceId: "d", question: "考试准备", taskType: "context_plan" });
  store.attachSnapshot({ id: task.id, snapshot: "prompt" });

  assert.equal(await executor.run(task.id), "failed");
  assert.equal(quota.calls.commit, 0);
  assert.equal(quota.calls.release, 1, "失败必须释放预订");
  const row = store.get(task.id);
  assert.equal(row.stage, "failed");
  assert.ok(store.isDataDestroyed(task.id));
  const failure = store.getDecrypted(task.id, ["failureReason"]).failureReason;
  assert.ok(failure.includes("云端规划生成失败"));
});

test("context_plan：快照为空白→failed（不调模型、阶段failed）", async () => {
  const provider = makeProvider([]);
  const { store, executor } = makeExecutor(provider, {});
  const task = store.create({ deviceId: "d", question: "词", taskType: "context_plan" });
  store.attachSnapshot({ id: task.id, snapshot: "   " }); // 空白 prompt → 防御拒绝
  assert.equal(await executor.run(task.id), "failed");
  assert.equal(provider.calls.length, 0);
  assert.equal(store.get(task.id).stage, "failed");
});

// —— v23 claimTitle 点破式标题：透传与数字对账（2026-09-21 财务深析改造）——

test("claimTitle：数字对得上的透传，编数的清空并记 warning（iOS 有短句回退）", async () => {
  const provider = makeProvider([
    agentJson("need_tools", {
      toolRequests: [{
        id: "t1",
        tool: "finance",
        query: "dynamic_query",
        parameters: {
          dynamicPlan: {
            source: "finance.transactions",
            filters: [],
            groupBy: [{ type: "field", field: "category" }],
            aggregations: [{ id: "cat_total", operation: "sum", field: "amount", unit: "元" }],
            derivations: [],
            limit: 10,
            evidenceLimit: 10,
          },
        },
      }],
    }),
    agentJson("final_claims", {
      title: "餐饮是本期的主去向",
      claims: [
        {
          summary: "餐饮 102 元",
          displayText: "本月餐饮支出合计 102 元，集中在晚间",
          claimTitle: "餐饮合计102元",
          metricAssertions: [{
            metricKey: "dynamic.finance_transactions.cat_total.__",
            value: -102,
            baselineValue: null,
            unit: "元",
            comparison: "餐饮",
            evidenceIDs: [],
          }],
          evidenceIDs: ["dynamic-finance_transactions.cat_total.__"],
          type: "change",
          confidence: 0.8,
        },
        {
          summary: "交通 18 元",
          displayText: "本月交通支出合计 18 元",
          // 编数标题：58 不在本条正文/断言，也不在 Ledger（-102/-60/-42/-18…）
          claimTitle: "打车花掉了58元",
          metricAssertions: [{
            metricKey: "dynamic.finance_transactions.cat_total.__",
            value: -18,
            baselineValue: null,
            unit: "元",
            comparison: "交通",
            evidenceIDs: [],
          }],
          evidenceIDs: ["dynamic-finance_transactions.cat_total.__"],
          type: "observation",
          confidence: 0.7,
        },
      ],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);

  const task = store.create({ deviceId: "device-title", question: "分析我的支出" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.claims.length, 2);
  assert.equal(result.claims[0].claimTitle, "餐饮合计102元");
  assert.equal(result.claims[1].claimTitle, null, "编数标题必须被清空");
  assert.ok(result.warnings.some((w) => w.startsWith("CLAIM_TITLE_INCONSISTENT")));
});

test("冻结任务块注入任务类型（v23 展开豁免的确定性识别）", async () => {
  const provider = makeProvider([
    agentJson("need_tools", {
      toolRequests: [{
        id: "t1",
        tool: "finance",
        query: "dynamic_query",
        parameters: {
          dynamicPlan: {
            source: "finance.transactions",
            filters: [],
            groupBy: [],
            aggregations: [{ id: "total", operation: "sum", field: "amount", unit: "元" }],
            derivations: [],
            limit: 5,
            evidenceLimit: 5,
          },
        },
      }],
    }),
    agentJson("final_claims", {
      claims: [{
        summary: "支出合计 319 元",
        displayText: "本期支出合计 319 元",
        metricAssertions: [{
          metricKey: "dynamic.finance_transactions.total.all",
          value: -319,
          baselineValue: null,
          unit: "元",
          comparison: null,
          evidenceIDs: [],
        }],
        evidenceIDs: [],
        type: "observation",
        confidence: 0.6,
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "device-kind", question: "深度分析我的消费", taskType: "deep_analysis" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "completed");
  const system = provider.calls[0].messages.find((m) => m.role === "system");
  assert.ok(system.content.includes("任务类型：deep_analysis"), "冻结任务块应含任务类型");
});

// —— 任务窗默认护栏（2026-09-24「问近一周答 180 天」根治）——

test("任务窗护栏：timeRange 缺省默认到冻结任务窗，显式宽窗不夹紧", async () => {
  const startMs = new Date("2026-08-03T00:00:00+08:00").getTime();
  const endMs = new Date("2026-08-06T00:00:00+08:00").getTime();
  const plan = (extra = {}) => ({
    source: "finance.transactions",
    filters: [],
    groupBy: [],
    aggregations: [{ id: "total", operation: "sum", field: "amount", unit: "元" }],
    derivations: [],
    limit: 10,
    evidenceLimit: 10,
    ...extra,
  });
  const provider = makeProvider([
    agentJson("need_tools", {
      toolRequests: [
        { id: "t-defaulted", tool: "finance", query: "dynamic_query", parameters: { dynamicPlan: plan() } },
        { id: "t-explicit", tool: "finance", query: "dynamic_query", parameters: { dynamicPlan: plan({ timeRange: { start: 1_700_000_000, end: 1_800_000_000 } }) } },
      ],
    }),
    agentJson("final_claims", {
      claims: [{ id: "c1", type: "observation", summary: "近几日支出不大", displayText: "近几日支出不大", evidenceIDs: [], metricAssertions: [] }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);

  const task = store.create({ deviceId: "device-clamp", question: "最近一周花了多少" });
  store.attachSnapshot({
    id: task.id,
    snapshot: JSON.stringify({
      ...SNAPSHOT,
      answerTask: {
        scenarioID: "",
        userQuestion: "最近一周花了多少",
        questionKind: "general",
        primaryTimeRange: { label: "问句指定：最近一周", start: startMs, end: endMs },
        answerChecklist: [],
      },
    }),
  });

  assert.equal(await executor.run(task.id), "completed");
  const toolTurn = provider.calls[1].messages.find((m) => m.content?.startsWith("toolResults:"));
  assert.ok(toolTurn, "第二轮应携带 toolResults");
  const payload = JSON.parse(toolTurn.content.slice("toolResults: ".length));

  // 缺省窗口：被默认到任务窗（8/3-8/5，sum=-18-28=-46），且带护栏提示
  const defaulted = payload.find((r) => r.toolRequestID === "t-defaulted");
  assert.equal(defaulted.status, "success");
  assert.equal(defaulted.metrics[0].value, -245, "timeRange 缺省应按任务窗过滤（8/3+8/4+8/5，含 8/5 购物）");
  assert.ok(
    (defaulted.warnings ?? []).some((w) => w.includes("TIME_RANGE_DEFAULTED_TO_TASK")),
    "应告知模型已按任务窗默认过滤"
  );

  // 显式窗口：尊重不夹紧（全窗 sum=-319）
  const explicit = payload.find((r) => r.toolRequestID === "t-explicit");
  assert.equal(explicit.status, "success");
  assert.equal(explicit.metrics[0].value, -319, "模型显式宽窗（个人基线场景）不得被夹紧");
  assert.ok(!(explicit.warnings ?? []).some((w) => w.includes("TIME_RANGE_DEFAULTED_TO_TASK")));
});

// —— 时间窗解析员（保险二，2026-09-24）——
// 客户端词表没冻结窗时，任务开始前用一次小 LLM 调用确定性解析问句时间；
// 任何故障静默回落无窗，绝不阻塞任务。

const NOW_MS = new Date("2026-09-24T23:00:00+08:00").getTime();
const SNAP_START_MS = NOW_MS - 180 * 86_400_000;

function snapshotWithQuestion(question, extra = {}) {
  return JSON.stringify({
    version: 1,
    generatedAt: new Date(NOW_MS).toISOString(),
    historyDays: 180,
    datasets: { ...SNAPSHOT.datasets },
    statics: {},
    ...extra,
  });
}

test("时间窗解析员：词表外时间(国庆以来)解析成冻结窗并回显 taskRange", async () => {
  const guoqingStartMs = new Date("2026-10-01T00:00:00+08:00").getTime();
  // 注意国庆在快照截止之后——用「五一以来」类已发生语义不合适，改用已过去的节日锚点：
  const parsedStartSec = Math.floor(new Date("2026-06-01T00:00:00+08:00").getTime() / 1000); // 例：6月以来
  const provider = makeProvider([
    JSON.stringify({ hasTime: true, startUnix: parsedStartSec, endUnix: Math.floor(NOW_MS / 1000), matchedText: "6月以来" }),
    agentJson("final_claims", {
      claims: [{ id: "c1", type: "observation", summary: "近几个月支出平稳", displayText: "近几个月支出平稳", evidenceIDs: [], metricAssertions: [] }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider, { injectedQuestionTimeResolver: undefined });
  const task = store.create({ deviceId: "d-resolver", question: "6月以来花了多少钱" });
  store.attachSnapshot({ id: task.id, snapshot: snapshotWithQuestion("6月以来花了多少钱") });

  assert.equal(await executor.run(task.id), "completed");
  // 解析出的窗口必须回显进结果 taskRange（iOS 据此显示范围标签）
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.ok(result.taskRange, "解析出的窗口应回显 taskRange");
  assert.equal(result.taskRange.start, parsedStartSec);
  assert.ok(result.taskRange.label.includes("问句解析"), `label 应注明来源: ${result.taskRange.label}`);
  // 第二轮模型请求的 system prompt 应包含冻结主时间范围行
  const sysMsg = provider.calls[1].messages.find((m) => m.role === "system");
  assert.ok(sysMsg.content.includes("主时间范围"), "冻结块应含主时间范围");
  void guoqingStartMs;
});

test("时间窗解析员：无时间词(hasTime=false)回落无窗兜底指令，任务正常完成", async () => {
  const provider = makeProvider([
    JSON.stringify({ hasTime: false }),
    agentJson("final_claims", {
      claims: [{ id: "c1", type: "observation", summary: "整体支出平稳", displayText: "整体支出平稳", evidenceIDs: [], metricAssertions: [] }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider, { injectedQuestionTimeResolver: undefined });
  const task = store.create({ deviceId: "d-notime", question: "我的钱都花哪了" });
  store.attachSnapshot({ id: task.id, snapshot: snapshotWithQuestion("我的钱都花哪了") });

  assert.equal(await executor.run(task.id), "completed");
  const sysMsg = provider.calls[1].messages.find((m) => m.role === "system");
  assert.ok(sysMsg.content.includes("未冻结"), "无窗时应注入无窗兜底指令");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.ok(!result.taskRange, "无时间词时不得回显窗口");
});

test("时间窗解析员：垃圾输出静默回落，任务不受阻", async () => {
  const provider = makeProvider([
    "我觉得这个问题需要看很多数据（无法给出JSON）",
    agentJson("final_claims", {
      claims: [{ id: "c1", type: "observation", summary: "结论", displayText: "结论", evidenceIDs: [], metricAssertions: [] }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider, { injectedQuestionTimeResolver: undefined });
  const task = store.create({ deviceId: "d-garbage", question: "最近购物花了多少" });
  store.attachSnapshot({ id: task.id, snapshot: snapshotWithQuestion("最近购物花了多少") });

  assert.equal(await executor.run(task.id), "completed", "解析员输出垃圾不得阻塞任务");
  const sysMsg = provider.calls[1].messages.find((m) => m.role === "system");
  assert.ok(sysMsg.content.includes("未冻结"));
});

test("时间窗解析员：窗口越快照界被截断（交非空保留）", async () => {
  const beyondSec = Math.floor((SNAP_START_MS - 30 * 86_400_000) / 1000); // 比快照早 30 天
  const futureSec = Math.floor((NOW_MS + 30 * 86_400_000) / 1000);        // 比快照晚 30 天
  const provider = makeProvider([
    JSON.stringify({ hasTime: true, startUnix: beyondSec, endUnix: futureSec, matchedText: "近一年" }),
    agentJson("final_claims", {
      claims: [{ id: "c1", type: "observation", summary: "年度概览", displayText: "年度概览", evidenceIDs: [], metricAssertions: [] }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider, { injectedQuestionTimeResolver: undefined });
  const task = store.create({ deviceId: "d-clamp", question: "近一年花了多少钱" });
  store.attachSnapshot({ id: task.id, snapshot: snapshotWithQuestion("近一年花了多少钱") });

  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.ok(Math.abs(result.taskRange.start - SNAP_START_MS / 1000) < 5, "start 应截断到快照起点");
  assert.ok(Math.abs(result.taskRange.end - NOW_MS / 1000) < 5, "end 应截断到快照截止");
});

test("时间窗解析员：旧客户端(无 answerTask)同样触发解析", async () => {
  const startSec = Math.floor((NOW_MS - 7 * 86_400_000) / 1000);
  const provider = makeProvider([
    JSON.stringify({ hasTime: true, startUnix: startSec, endUnix: Math.floor(NOW_MS / 1000), matchedText: "最近一周" }),
    agentJson("final_claims", {
      claims: [{ id: "c1", type: "observation", summary: "一周支出", displayText: "一周支出", evidenceIDs: [], metricAssertions: [] }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider, { injectedQuestionTimeResolver: undefined });
  const task = store.create({ deviceId: "d-legacy", question: "最近一周花了多少钱" });
  // 旧客户端快照：顶层无 answerTask 键
  store.attachSnapshot({ id: task.id, snapshot: snapshotWithQuestion("最近一周花了多少钱") });

  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.taskRange.start, startSec, "旧客户端问句时间同样冻结");
});

// —— S2 融合版：确定性台账（financeEvidenceLedger）注入与核验（2026-10-18）——

const LEDGER_SNAPSHOT = {
  ...SNAPSHOT,
  financeEvidenceLedger: "【窗口】本期 2026-04-21 ~ 2026-10-17；上期 2025-10-23 ~ 2026-04-20。\n总支出从上期的 170289.12 元变为本期的 185275.70 元（增加 14986.58 元，+8.8%）。\n【分期承诺全景】\n  60期×2533.33元/期：在库60行（合同本金与利率未提供，不得假设利息成本）。\n【已确认事实与已知风险】\n  1. 预算数据未进本台账：不得宣称超预算或达成预算。",
};

test("S2台账：快照带台账→首轮system注入<finance_evidence_ledger>；老快照不注入", async () => {
  const provider = makeProvider([agentJson("final_claims", { claims: [] })]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "device-ledger", question: "分析我的支出" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(LEDGER_SNAPSHOT) });
  await executor.run(task.id);

  const system0 = provider.calls[0].messages.find((m) => m.role === "system");
  assert.ok(system0.content.includes("<finance_evidence_ledger>\n【窗口】本期 2026-04-21"), "带台账快照必须注入台账段（内容级断言：v26提示词本身提及标签名，不能只查标签）");
  assert.ok(system0.content.includes("185275.70"), "台账数字必须在 system 消息里");

  // 老客户端回归：无字段不注入
  const provider2 = makeProvider([agentJson("final_claims", { claims: [] })]);
  const { store: store2, executor: executor2 } = makeExecutor(provider2);
  const task2 = store2.create({ deviceId: "device-old", question: "分析我的支出" });
  store2.attachSnapshot({ id: task2.id, snapshot: JSON.stringify(SNAPSHOT) });
  await executor2.run(task2.id);
  const systemOld = provider2.calls[0].messages.find((m) => m.role === "system");
  assert.ok(!systemOld.content.includes("【窗口】本期 2026-04-21"), "老快照不得注入台账内容");
});

test("S2台账：claim直接引用台账数字（无工具断言）不被误撤——台账数字=已核验来源", async () => {
  const provider = makeProvider([
    agentJson("final_claims", {
      title: "支出微增但结余承压",
      narrativeSummary: "总支出本期 185275.70 元，比上期多 14986.58 元。",
      claims: [{
        summary: "总支出对比",
        displayText: "总支出从上期的 170289.12 元变为本期的 185275.70 元（增加 14986.58 元）",
        metricAssertions: [],
        evidenceIDs: [],
        type: "change",
        confidence: 0.8,
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "device-ledger2", question: "最近支出怎么样" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(LEDGER_SNAPSHOT) });
  const status = await executor.run(task.id);
  assert.equal(status, "completed");
  const fetched = store.getDecrypted(task.id, ["result"]);
  const result = JSON.parse(fetched.result);
  assert.equal(result.claims.length, 1, "引用台账数字的 claim 不应被 NUMERIC_CLAIM_UNVERIFIED 撤回");
  assert.ok(result.title.includes("结余"), "叙事字段数字来自台账不应被清空");
});

test("S2台账：输出混入自我对话→claim撤回+触发修复轮，修复后干净交付", async () => {
  const provider = makeProvider([
    agentJson("final_claims", {
      claims: [{
        displayText: "餐饮支出 102 元。等等，让我重新核对一下这个数字对不对",
        metricAssertions: [],
        evidenceIDs: [],
        type: "observation",
      }],
    }),
    agentJson("final_claims", {
      title: "餐饮平稳",
      claims: [{
        displayText: "本期没有发现值得调整的异常",
        metricAssertions: [],
        evidenceIDs: [],
        type: "observation",
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "device-selftalk", question: "分析支出" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });
  const status = await executor.run(task.id);
  assert.equal(status, "completed");
  const fetched = store.getDecrypted(task.id, ["result"]);
  const result = JSON.parse(fetched.result);
  assert.equal(result.claims.length, 1);
  assert.ok(!result.claims[0].displayText.includes("等等"), "污染 claim 不得交付");
  // 修复轮被触发过（第二轮模型调用收到撤回原因）
  assert.ok(provider.calls.length >= 2, "污染必须触发修复轮");
});

// —— 全景体检台账（2026-11-01 全景版跨域洞察）——

const CHECKUP_SNAPSHOT = {
  ...SNAPSHOT,
  crossDomainCheckup: "【窗口】本期 2026-10-02 ~ 2026-10-31（30 天）；上期（环比基线）2026-09-02 ~ 2026-10-01（30 天）。\n【各领域体检·本期 vs 上期】\n  习惯：戒烟：达标 3 天→12 天（本期记录 30 天），累计 117 支，日均 3.9 支。\n【同变候选】\n  睡眠时长 与 每日支出：r=+0.52（同向变化，对齐 24 天，相关性中等）。",
};

test("全景台账：快照带 crossDomainCheckup→system 注入<cross_domain_checkup>；老快照不注入", async () => {
  const provider = makeProvider([agentJson("final_claims", { claims: [] })]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "device-checkup", question: "整体过得怎么样" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(CHECKUP_SNAPSHOT) });
  await executor.run(task.id);

  const system0 = provider.calls[0].messages.find((m) => m.role === "system");
  // 内容级断言（v28 提示词本身提及标签名，不能只查标签——S2台账测试同款坑）
  assert.ok(system0.content.includes("<cross_domain_checkup>\n【窗口】本期 2026-10-02"), "带体检台账快照必须注入台账段");
  assert.ok(system0.content.includes("累计 117 支"), "台账内容必须进 system 消息");

  const provider2 = makeProvider([agentJson("final_claims", { claims: [] })]);
  const { store: store2, executor: executor2 } = makeExecutor(provider2);
  const task2 = store2.create({ deviceId: "device-checkup-old", question: "整体过得怎么样" });
  store2.attachSnapshot({ id: task2.id, snapshot: JSON.stringify(SNAPSHOT) });
  await executor2.run(task2.id);
  const systemOld = provider2.calls[0].messages.find((m) => m.role === "system");
  assert.ok(!systemOld.content.includes("累计 117 支"), "老快照不得注入体检台账内容");
});

test("全景台账：claim 引用台账小数字（117 支）不被误撤——体检数字进核验白名单", async () => {
  const provider = makeProvider([
    agentJson("final_claims", {
      title: "戒烟记录在回暖",
      claims: [{
        summary: "习惯体检",
        domain: "finance", // 唯一在场数据集 = finance（CHECKUP_SNAPSHOT 只有财务数据）
        displayText: "戒烟习惯本期记录 117 支（日均 3.9 支），达标天数从 3 天升到 12 天",
        metricAssertions: [],
        evidenceIDs: [],
        type: "change",
        confidence: 0.8,
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "device-checkup2", question: "最近30天整体怎么样" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(CHECKUP_SNAPSHOT) });
  const status = await executor.run(task.id);
  assert.equal(status, "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.claims.length, 1, "引用体检台账数字（117/3.9/12/3）的 claim 不应被 NUMERIC_CLAIM_UNVERIFIED 撤回");
});

// —— 全景体检（2026-11-01 复查意见必修 2/3）：覆盖闸门与解读闸门 ——

const PANORAMA_SNAPSHOT = {
  ...AUG_SEP_SNAPSHOT,
  crossDomainCheckup: "【窗口】本期 2026-08-21 ~ 2026-09-19（30 天）。\n【各领域体检·本期 vs 上期】\n  财务：总支出从上期 0 元变为本期 20 元。\n  健康·睡眠：日均时长上期 7.0 小时→本期 5.9 小时。\n  习惯：戒烟：控制内 3/30 天，累计 117 支。",
  answerTask: {
    scenarioID: "crossDomain",
    userQuestion: "整体过得怎么样",
    questionKind: "correlation",
    primaryTimeRange: { label: "最近30天", start: sec("2026-08-20"), end: sec("2026-09-19") },
    answerChecklist: [],
  },
  datasets: {
    ...AUG_SEP_SNAPSHOT.datasets,
    "health.sleep": {
      fields: [{ name: "date", type: "date" }, { name: "value", type: "number", unit: "小时" }],
      rows: [
        { id: "sl1", occurredAt: "2026-09-01", date: "2026-09-01", value: 5.5 },
        { id: "sl2", occurredAt: "2026-09-10", date: "2026-09-10", value: 6.2 },
      ],
    },
    "habit.daily": {
      fields: [{ name: "date", type: "date" }, { name: "habit", type: "text" }, { name: "value", type: "number" }],
      rows: [
        { id: "hb1", occurredAt: "2026-09-02", date: "2026-09-02", habit: "戒烟", value: 1 },
      ],
    },
  },
};

test("全景覆盖闸门：缺域触发修复轮点名补齐，补齐后正常交付", async () => {
  const provider = makeProvider([
    // 第一轮只交财务一条 → 覆盖闸门点名 health/habit
    agentJson("final_claims", {
      claims: [{ id: "c1", domain: "finance", displayText: "记录不足，暂时无法判断支出结构", metricAssertions: [], evidenceIDs: [] }],
    }),
    // 第二轮补齐全部领域
    agentJson("final_claims", {
      claims: [
        { id: "c1", domain: "finance", displayText: "记录不足，暂时无法判断支出结构", metricAssertions: [], evidenceIDs: [] },
        { id: "c2", domain: "health", displayText: "记录不足，睡眠样本太少", metricAssertions: [], evidenceIDs: [] },
        { id: "c3", domain: "habit", displayText: "戒烟累计 117 支（台账）", metricAssertions: [], evidenceIDs: [] },
      ],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-pano1", question: "整体过得怎么样" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(PANORAMA_SNAPSHOT) });
  assert.equal(await executor.run(task.id), "completed");
  assert.ok(provider.calls.length >= 2, "缺域必须触发修复轮");
  const repairMsg = provider.calls[1].messages.find((m) => m.role === "user" && m.content.includes("逐域覆盖"));
  assert.ok(repairMsg, "修复轮必须点名缺失领域");
  assert.ok(repairMsg.content.includes("health") && repairMsg.content.includes("habit"));
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.claims.length, 3);
  assert.ok(!result.warnings.some((w) => w.startsWith("DOMAIN_COVERAGE_MISSING")), "补齐后不再带缺域警告");
});

test("全景覆盖闸门：修复后仍缺域 → 如实带 DOMAIN_COVERAGE_MISSING 交付", async () => {
  const provider = makeProvider([
    agentJson("final_claims", {
      claims: [{ id: "c1", domain: "finance", displayText: "记录不足，暂时无法判断支出结构", metricAssertions: [], evidenceIDs: [] }],
    }),
    agentJson("final_claims", {
      claims: [{ id: "c1", domain: "finance", displayText: "记录不足，暂时无法判断支出结构", metricAssertions: [], evidenceIDs: [] }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-pano2", question: "整体过得怎么样" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(PANORAMA_SNAPSHOT) });
  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  const missing = result.warnings.find((w) => w.startsWith("DOMAIN_COVERAGE_MISSING"));
  assert.ok(missing, "修复后仍缺域必须带警告交付");
  assert.match(missing, /health/);
  assert.match(missing, /habit/);
});

test("解读闸门：无想法/记忆证据的动机类 interpretation 剥离，claim 保留", async () => {
  // 只带财务数据集（覆盖闸门无额外欠账），聚焦解读剥离本身
  const provider = makeProvider([
    agentJson("final_claims", {
      claims: [{
        id: "c1",
        domain: "finance",
        displayText: "烟酒分类本期出现 3 笔支出（台账）",
        interpretation: "这像是高压环境下的一种补偿性消费",
        metricAssertions: [],
        evidenceIDs: [],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-interp", question: "整体过得怎么样" });
  const interpSnapshot = { ...PANORAMA_SNAPSHOT, datasets: AUG_SEP_SNAPSHOT.datasets };
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(interpSnapshot) });
  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.equal(result.claims.length, 1, "claim 本身保留");
  assert.notEqual(result.claims[0].interpretation, "这像是高压环境下的一种补偿性消费", "无依据动机解读必须剥离");
  assert.ok(result.warnings.some((w) => w.startsWith("INTERPRETATION_UNGROUNDED")), "剥离必须记 warning");
});

// —— v27 报告结构：章节引用核验与降级 ——

function reportFinal(sections, claimsExtra = {}) {
  return agentJson("final_claims", {
    claims: [
      { id: "c1", displayText: "总支出较上一可比期明显上升，结余空间收窄", metricAssertions: [], evidenceIDs: [], type: "change" },
      { id: "c2", displayText: "7 月起支出跳上台阶", metricAssertions: [], evidenceIDs: [], type: "change" },
      { id: "c3", displayText: "固定支出与车贷同源，不暂停会双记", metricAssertions: [], evidenceIDs: [], type: "risk" },
      ...((claimsExtra.more ?? [])),
    ],
    reportStructure: { sections, conclusionItems: [{ claimID: "c2", sub: "回看下月账单是否只记一笔" }], disclosureNotes: ["· 口径：排除对账调整"] },
    ...claimsExtra.top ?? {},
  });
}

test("v27报告结构：合法引用保留+图表表态保留+落库回传", async () => {
  const provider = makeProvider([
    reportFinal([
      { no: "一", title: "收支总览", kicker: "两头受挤的半年", paragraphClaimIDs: ["c1", "c2"],
        chartHint: { kind: "trend", dataset: "finance.transactions", caption: "图 1｜月度支出·7月起跳上台阶" }, notice: null },
      { no: "二", title: "风险", kicker: null, paragraphClaimIDs: ["c9"], chartHint: null,  // 死引用段
        notice: { bodyClaimID: "c3", window: "截止 2026-10-20" } },
    ]),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "dev-rs1", question: "分析支出" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });
  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  assert.ok(result.reportStructure, "reportStructure 应回传");
  const secs = result.reportStructure.sections;
  assert.equal(secs.length, 1, "死引用段（c9 全灭）应整节丢弃");
  assert.equal(secs[0].paragraphClaimIDs.length, 2);
  assert.equal(secs[0].chartHint.kind, "trend", "合法图表表态应保留");
  assert.equal(secs[0].kicker, "两头受挤的半年");
  assert.equal(result.reportStructure.conclusionItems.length, 1);
  assert.equal(result.reportStructure.disclosureNotes.length, 1);
});

test("v27报告结构：kicker 编数字→置空该字段但保留段落；无 chartHint 数据集→剥离", async () => {
  const provider = makeProvider([
    reportFinal([
      { no: "一", title: "总览", kicker: "结余薄了 99999 元", paragraphClaimIDs: ["c1"],
        chartHint: { kind: "pie", dataset: "", caption: "图 1" }, notice: null },
    ]),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "dev-rs2", question: "分析支出" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });
  assert.equal(await executor.run(task.id), "completed");
  const result = JSON.parse(store.getDecrypted(task.id, ["result"]).result);
  const sec = result.reportStructure.sections[0];
  assert.equal(sec.kicker, null, "kicker 白名单外数字（99999）应置空");
  assert.equal(sec.chartHint, null, "非法 kind/空 dataset 的 chartHint 应剥离");
  assert.equal(sec.paragraphClaimIDs.length, 1, "段落本身保留");
});

// —— 追问上云（2026-11-10 东林拍板：追问与深度分析同通道）：父报告结论摘要
// 随快照上行注入 <parent_report_context>；旧快照无字段=行为不变 ——

test("追问上下文：快照带 parentReportBrief → system 注入父报告块；无字段不注入", async () => {
  const withBrief = { ...SNAPSHOT, parentReportBrief: "【父报告】根问题：算一下我半年来每个月的恩格尔系数\n· 五个完整月系数 49.9%~51.0%" };
  const provider = makeProvider([
    agentJson("final_claims", {
      claims: [{
        displayText: "结合父报告口径：五个完整月系数稳定",
        metricAssertions: [],
        evidenceIDs: ["finance.transactions#0"],
      }],
    }),
  ]);
  const { store, executor } = makeExecutor(provider);
  const task = store.create({ deviceId: "d-fup", question: "为什么5月占比那么高？" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(withBrief) });
  assert.equal(await executor.run(task.id), "completed");
  const systemContent = provider.calls[0].messages.find((m) => m.role === "system").content;
  assert.ok(systemContent.includes("<parent_report_context>"), "父报告块必须注入 system");
  assert.ok(systemContent.includes("算一下我半年来每个月的恩格尔系数"), "父报告根问题随块上行");

  const noBriefProvider = makeProvider([
    agentJson("final_claims", {
      claims: [{ displayText: "本月餐饮支出多发生在工作日", metricAssertions: [], evidenceIDs: ["finance.transactions#0"] }],
    }),
  ]);
  const noBrief = makeExecutor(noBriefProvider);
  const task2 = noBrief.store.create({ deviceId: "d-fup-none", question: "q" });
  noBrief.store.attachSnapshot({ id: task2.id, snapshot: JSON.stringify(SNAPSHOT) });
  assert.equal(await noBrief.executor.run(task2.id), "completed");
  const sys2 = noBriefProvider.calls[0].messages.find((m) => m.role === "system").content;
  assert.ok(!sys2.includes("<parent_report_context>"), "旧快照无字段不得注入空块");
});

test("本地时区日期格式化：UTC+8 零点不再因 toISOString 错位为前一天", () => {
  const snapshot = {
    version: 1,
    generatedAt: "2026-11-15T12:00:00+08:00",
    datasets: {
      "finance.transactions": {
        coveredFrom: "2026-11-01T00:00:00+08:00",
        rows: [{ occurredAt: "2026-11-01T00:00:00+08:00", amount: 50 }],
      },
    },
  };
  const offset = extractSnapshotTimezoneOffsetMinutes(snapshot);
  assert.equal(offset, 480);
  const nov1LocalMidnightMs = Date.parse("2026-11-01T00:00:00+08:00");
  assert.equal(formatLocalDay(nov1LocalMidnightMs, offset), "2026-11-01");
});

test("额度释放自身抛错：任务仍须落 failed，不能卡在 running", async () => {
  const provider = makeProvider([]); // provider 耗尽 → 走失败分支
  const quota = makeQuotaLedger();
  quota.release = () => { throw new Error("ledger down"); };
  const { store, executor } = makeExecutor(provider, {
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
  });
  const task = store.create({ deviceId: "d", question: "q" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify(SNAPSHOT) });

  assert.equal(await executor.run(task.id), "failed");
  assert.equal(store.get(task.id).status, "failed");
});

test("period_replay 卡片不可落库时不扣费，省略空列表时首次即可交付", async () => {
  const legacy = JSON.parse(VALID_INSIGHT);
  delete legacy.cards[0].evidence;
  delete legacy.suggestedQuestions;
  const good = await runReplayWith([JSON.stringify(legacy)]);
  assert.equal(good.provider.calls.length, 1);
  assert.equal(good.quota.calls.commit, 1);
  assert.equal(JSON.parse(good.store.getDecrypted(good.task.id, ["result"]).result).output, VALID_INSIGHT);
  legacy.cards[0].type = "unsupported";
  const bad = await runReplayWith(Array(2).fill(JSON.stringify(legacy)));
  assert.equal(bad.status, "failed");
  assert.equal(bad.quota.calls.commit, 0);
  assert.equal(bad.quota.calls.release, 1);
  assert.equal(bad.pushes.length, 0);
});
