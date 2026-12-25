// AI2 · A2 云端回放路由一致性（2026-12-19 后端优化执行包 A2.1 / A2.3 之 A2-01、A2-02、A2-07）
//
// 背景：七天内 23 个周期回放任务全部失败（44 次调用无一成功）。根因是执行器初始化时
// 固定了「深度分析」那条通道的供应商——回放任务的日志写 qwen/qwen3.7-flash，实际请求
// 却发给 DeepSeek 通道（上游 400「查无此模型」）。此前只有单一 fake provider 的测试，
// 永远发现不了「谁真正收到请求」。本文件同时注入多个模拟客户端并断言实际收件方。
//
// 全部数据为合成样例；所有上游请求经桩 fetch 拦截，零外网连接。
import assert from "node:assert/strict";
import { test } from "node:test";

import {
  DEEPSEEK_BASE,
  QWEN_INSIGHT,
  VALID_DIGEST,
  VALID_INSIGHT,
  VALID_PLAN,
  adapter,
  createDigestTask,
  createPlanTask,
  createReplayTask,
  httpResponse,
  makeHarness,
  makeVendor,
  withUpstream,
} from "./fixtures/cloudTaskTestKit.js";
import { insightMaxTokensFor } from "../src/config.js";

const harnessWithAdapters = (extras = {}, startMs) => makeHarness({
  vendors: { deepseek: adapter("deepseek"), qwen: adapter("qwen") },
  extras,
  startMs,
});

// ============================================================================
// A2-01 路由一致性：实际客户端、模型、用途、输出上限、日志、额度全部对得上
// ============================================================================

test("A2-01 异厂商：深度分析=deepseek、回放=qwen → qwen 收到 1 次、deepseek 收到 0 次，日志与实际通道一致", async () => {
  const deepseek = makeVendor("deepseek");
  const qwen = makeVendor("qwen", [VALID_INSIGHT]);
  const h = makeHarness({ vendors: { deepseek, qwen }, extras: { insightRoute: QWEN_INSIGHT } });
  const task = createReplayTask(h.store, { periodType: "monthly" });

  assert.equal(await h.executor.run(task.id), "completed");

  // 真正收到请求的是 qwen 通道；deepseek 零请求（旧行为：deepseek 收到 qwen3.7-flash）
  assert.equal(qwen.calls.length, 1, "qwen 应收到恰好 1 次请求");
  assert.equal(deepseek.calls.length, 0, "deepseek 不应收到任何请求");
  assert.equal(qwen.calls[0].model, "qwen3.7-flash");
  // 输出上限按周期档位分档（monthly ≥ 8192）；参数全部取回放路由
  assert.equal(qwen.calls[0].maxTokens, insightMaxTokensFor("monthly", QWEN_INSIGHT.maxTokens));
  assert.equal(qwen.calls[0].temperature, QWEN_INSIGHT.temperature);
  assert.equal(qwen.calls[0].reasoningEffort, QWEN_INSIGHT.reasoningEffort);

  // 日志：一行 = 一次真实请求，provider/model/用途与实际一致
  assert.equal(h.log.rows.length, 1);
  assert.equal(h.log.rows[0].entry.provider, "qwen");
  assert.equal(h.log.rows[0].entry.model, "qwen3.7-flash");
  assert.equal(h.log.rows[0].entry.purpose, "cloud_period_replay");
  assert.equal(h.log.rows[0].finish.status, "success");

  // 用户额度按任务计：提交 1 次，不随网络尝试重复
  assert.equal(h.quota.calls.commit, 1);
  assert.equal(h.quota.calls.release, 0);
  assert.equal(h.quota.calls.reserve[0].mode, "legacy");
});

test("A2-01 反向异厂商：深度分析=qwen、回放=deepseek → deepseek 收到 1 次、qwen 收到 0 次", async () => {
  const deepseek = makeVendor("deepseek", [VALID_INSIGHT]);
  const qwen = makeVendor("qwen");
  const h = makeHarness({
    vendors: { deepseek, qwen },
    base: { provider: "qwen", model: "qwen3.7-flash", temperature: 0.2, maxTokens: 16384, reasoningEffort: "medium" },
    extras: { insightRoute: { provider: "deepseek", model: "deepseek-flash", temperature: 0.3, maxTokens: 4096, reasoningEffort: "low" } },
  });
  const task = createReplayTask(h.store);

  assert.equal(await h.executor.run(task.id), "completed");
  assert.equal(deepseek.calls.length, 1);
  assert.equal(qwen.calls.length, 0);
  assert.equal(deepseek.calls[0].model, "deepseek-flash");
  assert.equal(h.log.rows[0].entry.provider, "deepseek");
  assert.equal(h.log.rows[0].entry.model, "deepseek-flash");
});

test("A2-01 同厂商不同模型：回放模型、温度、思考档、输出上限都取回放路由，不取深度分析路由", async () => {
  const deepseek = makeVendor("deepseek", [VALID_INSIGHT]);
  const h = makeHarness({
    vendors: { deepseek },
    extras: { insightRoute: { provider: "deepseek", model: "deepseek-flash", temperature: 0.3, maxTokens: 2048, reasoningEffort: "low" } },
  });
  const task = createReplayTask(h.store, { periodType: "weekly" });

  assert.equal(await h.executor.run(task.id), "completed");
  assert.equal(deepseek.calls.length, 1);
  assert.equal(deepseek.calls[0].maxTokens, 2048, "weekly 维持回放路由原值");
  assert.equal(deepseek.calls[0].temperature, 0.3);
  assert.equal(deepseek.calls[0].reasoningEffort, "low");
});

test("A2-01 专用路由缺省：合法缺省链回退到基础路由（回放→基础；摘要→基础；规划→基础）", async () => {
  const deepseek = makeVendor("deepseek", [VALID_INSIGHT, VALID_DIGEST, VALID_PLAN]);
  const h = makeHarness({ vendors: { deepseek } }); // 三条专用路由都不传

  const replay = createReplayTask(h.store);
  assert.equal(await h.executor.run(replay.id), "completed");
  assert.equal(await h.executor.run(createDigestTask(h.store).id), "completed");
  assert.equal(await h.executor.run(createPlanTask(h.store).id), "completed");

  assert.deepEqual(deepseek.calls.map((call) => call.model), ["deepseek-flash", "deepseek-flash", "deepseek-flash"]);
  assert.deepEqual(h.log.rows.map((row) => row.entry.purpose),
    ["cloud_period_replay", "cloud_replay_digest", "cloud_context_plan"]);
  for (const row of h.log.rows) {
    assert.equal(row.entry.provider, "deepseek");
    assert.equal(row.entry.model, "deepseek-flash");
  }
});

test("A2-01 摘要缺省链：digestRoute 缺省 → 落到洞察路由（qwen），不落到基础路由", async () => {
  const deepseek = makeVendor("deepseek");
  const qwen = makeVendor("qwen", [VALID_DIGEST]);
  const h = makeHarness({ vendors: { deepseek, qwen }, extras: { insightRoute: QWEN_INSIGHT } });

  assert.equal(await h.executor.run(createDigestTask(h.store).id), "completed");
  assert.equal(qwen.calls.length, 1);
  assert.equal(deepseek.calls.length, 0);
  assert.equal(h.log.rows[0].entry.purpose, "cloud_replay_digest");
  assert.equal(h.log.rows[0].entry.provider, "qwen");
  assert.equal(h.log.rows[0].entry.model, "qwen3.7-flash");
});

test("A2-01 规划：contextPlanRoute 的客户端/模型/用途/chat 池额度一致", async () => {
  const deepseek = makeVendor("deepseek");
  const qwen = makeVendor("qwen", [VALID_PLAN]);
  const h = makeHarness({ vendors: { deepseek, qwen }, extras: { contextPlanRoute: QWEN_INSIGHT } });

  assert.equal(await h.executor.run(createPlanTask(h.store).id), "completed");
  assert.equal(qwen.calls.length, 1);
  assert.equal(deepseek.calls.length, 0);
  assert.equal(qwen.calls[0].model, "qwen3.7-flash");
  assert.equal(h.log.rows[0].entry.purpose, "cloud_context_plan");
  assert.equal(h.log.rows[0].entry.provider, "qwen");
  assert.equal(h.quota.calls.reserve[0].quotaType, "chat");
  assert.equal(h.quota.calls.commit, 1);
});

test("A2-01 显式供应商不存在：零外发、任务 failed、失败原因带受控错误码、额度释放、不推送", async () => {
  const deepseek = makeVendor("deepseek");
  const qwen = makeVendor("qwen");
  const h = makeHarness({
    vendors: { deepseek, qwen },
    extras: { insightRoute: { provider: "ghost-vendor", model: "qwen3.7-flash", temperature: 0.3, maxTokens: 4096 } },
  });
  const task = createReplayTask(h.store);

  assert.equal(await h.executor.run(task.id), "failed");
  assert.equal(deepseek.calls.length + qwen.calls.length, 0, "未注册供应商不得外发，也不得改走别的供应商");

  const row = h.store.getDecrypted(task.id, ["failureReason"]);
  assert.ok(row.failureReason.includes("CLOUD_ANALYSIS_PROVIDER_MISSING"), row.failureReason);
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.pushes.length, 0);
  assert.equal(h.log.rows.length, 0, "未发出的请求不产生调用日志");
  assert.deepEqual(h.clock.waits, []);
});

test("A2-01 配置自身错配（供应商已注册、模型却属于别家）：只发 1 次、不重试、不改走别家、失败原因不含上游正文", async () => {
  // 显式把 qwen 的模型名配到 deepseek 通道——这正是线上组合的直接写照。
  // 执行器不得自行猜厂商换通道，只能如实发给配置的通道，并把确定性失败如实报告。
  const h = harnessWithAdapters({
    insightRoute: { provider: "deepseek", model: "qwen3.7-flash", temperature: 0.3, maxTokens: 4096 },
  });
  const task = createReplayTask(h.store);

  await withUpstream({
    deepseek: [httpResponse(400, { error: { message: "Model Not Exist SYNTH-UPSTREAM-BODY-MARKER" } })],
  }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "failed");
    assert.equal(requests.deepseek?.length, 1, "确定性 400 只发 1 次");
    assert.equal(requests.qwen, undefined, "不得偷偷改走 qwen");
    assert.equal(requests.deepseek[0].body.model, "qwen3.7-flash", "发给配置的通道、带配置的模型名");
  });

  const reason = h.store.getDecrypted(task.id, ["failureReason"]).failureReason;
  assert.ok(!reason.includes("SYNTH-UPSTREAM-BODY-MARKER"), "上游正文不得进入失败原因");
  assert.deepEqual(h.clock.waits, [], "确定性错误零退避");
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.quota.calls.commit, 0);
});

test("A2-01 深度分析多轮循环：始终走基础路由，日志 provider/model 与实际通道一致", async () => {
  const agentJson = (status, extra = {}) => JSON.stringify({ status, reasoning: "r", toolRequests: [], claims: [], warnings: [], ...extra });
  const finalClaims = agentJson("final_claims", {
    claims: [{ displayText: "支出整体平稳", metricAssertions: [], evidenceIDs: [] }],
  });
  const deepseek = makeVendor("deepseek", [agentJson("need_more_analysis"), finalClaims]);
  const qwen = makeVendor("qwen");
  const h = makeHarness({ vendors: { deepseek, qwen }, extras: { insightRoute: QWEN_INSIGHT } });
  const task = h.store.create({ deviceId: "device-da", question: "分析我的支出" });
  h.store.attachSnapshot({
    id: task.id,
    snapshot: JSON.stringify({
      version: 1,
      datasets: { "finance.transactions": { fields: [{ name: "amount", type: "number" }], rows: [{ date: "2026-08-01", amount: -32 }] } },
      statics: {},
    }),
  });

  assert.equal(await h.executor.run(task.id), "completed");
  assert.equal(deepseek.calls.length, 2);
  assert.equal(qwen.calls.length, 0);
  for (const call of deepseek.calls) assert.equal(call.model, "deepseek-flash");
  assert.deepEqual(h.log.rows.map((row) => `${row.entry.purpose}@${row.entry.provider}/${row.entry.model}`),
    ["cloud_deep_analysis@deepseek/deepseek-flash", "cloud_deep_analysis@deepseek/deepseek-flash"]);
});

test("A2-01 深度报告：writer/checker 各走专用路由，不被默认路由覆盖；缺失配置不静默降级", async () => {
  const REPORT = "# 标题\n\n导语段。\n\n房租 5000 元。\n\n数据说明：无。";
  const writer = { provider: "qwen", model: "qwen-writer", temperature: 0.2, maxTokens: 8192, reasoningEffort: "medium", timeoutMs: 120_000 };
  const checker = { provider: "deepseek", model: "deepseek-checker", temperature: 0, maxTokens: 16384, reasoningEffort: "low", timeoutMs: 120_000 };
  // 基础路由指向第三家：任何子阶段落到它都算「被默认路由覆盖」
  const MOONSHOT_BASE = { provider: "moonshot", model: "kimi-base", temperature: 0.2, maxTokens: 4096 };
  const snapshot = JSON.stringify({
    generatedAt: "2026-11-07T12:00:00+08:00",
    historyDays: 30,
    datasets: {
      "finance.transactions": { rows: [
        { occurredAt: "2026-11-01T00:00:00+08:00", amount: 5000, type: "expense", category: "房租", text: "", account: "现金" },
      ] },
    },
  });
  const freshVendors = () => ({
    deepseek: makeVendor("deepseek", ['{"problems":[]}']),
    qwen: makeVendor("qwen", [REPORT]),
    moonshot: makeVendor("kimi"),
  });
  const createReportTask = (store) => {
    const task = store.create({ deviceId: "dev", question: "整体怎么样", taskType: "deep_report" });
    store.attachSnapshot({ id: task.id, snapshot });
    return task;
  };

  // (1) 专用路由齐全：writer→qwen、checker→deepseek，默认路由零参与
  const vendors = freshVendors();
  const h = makeHarness({ vendors, base: MOONSHOT_BASE, extras: { deepReportRoutes: { writer, checker } } });
  const task = createReportTask(h.store);
  assert.equal(await h.executor.run(task.id), "completed");
  assert.equal(vendors.qwen.calls.length, 1, "writer 1 次");
  assert.equal(vendors.deepseek.calls.length, 1, "checker 1 次");
  assert.equal(vendors.moonshot.calls.length, 0, "默认路由不参与深度报告");
  assert.equal(vendors.qwen.calls[0].model, "qwen-writer");
  assert.equal(vendors.qwen.calls[0].timeoutMs, 120_000);
  assert.equal(vendors.deepseek.calls[0].model, "deepseek-checker");
  assert.deepEqual(vendors.deepseek.calls[0].responseFormat, { type: "json_object" });
  assert.deepEqual(
    h.log.rows.map((row) => `${row.entry.purpose}@${row.entry.provider}/${row.entry.model}`).sort(),
    ["cloud_deep_report_checker@deepseek/deepseek-checker", "cloud_deep_report_writer@qwen/qwen-writer"],
  );
  assert.equal(h.quota.calls.reserve[0].quotaType, "deepAnalysis");
  assert.equal(h.quota.calls.commit, 1);
  assert.equal(h.pushes.length, 1);

  // (2) 专用路由缺失：直接失败，不落到基础路由
  const vendors2 = freshVendors();
  const h2 = makeHarness({ vendors: vendors2, base: MOONSHOT_BASE });
  const task2 = createReportTask(h2.store);
  assert.equal(await h2.executor.run(task2.id), "failed");
  assert.equal(vendors2.qwen.calls.length + vendors2.deepseek.calls.length + vendors2.moonshot.calls.length, 0);
  assert.ok(h2.store.getDecrypted(task2.id, ["failureReason"]).failureReason.includes("DEEP_REPORT_ROUTES_MISSING"));
  assert.equal(h2.quota.calls.commit, 0);

  // (3) writer 指向未注册供应商：零外发（checker 已注册也不得先发）
  const vendors3 = freshVendors();
  const h3 = makeHarness({
    vendors: vendors3,
    base: MOONSHOT_BASE,
    extras: { deepReportRoutes: { writer: { ...writer, provider: "ghost-writer" }, checker } },
  });
  const task3 = createReportTask(h3.store);
  assert.equal(await h3.executor.run(task3.id), "failed");
  assert.equal(vendors3.qwen.calls.length + vendors3.deepseek.calls.length + vendors3.moonshot.calls.length, 0);
  assert.ok(h3.store.getDecrypted(task3.id, ["failureReason"]).failureReason.includes("CLOUD_ANALYSIS_PROVIDER_MISSING"));
  assert.equal(h3.log.rows.length, 0, "未发出的请求不产生调用日志");
});

// ============================================================================
// A2-02 确定性错误（上游 4xx）：只发一次、零退避、不进内容修复轮
// ============================================================================

test("A2-02 上游连续 400：仅 1 次调用、0 次退避、无第二轮内容修复，任务 failed 且释放会员预留", async () => {
  const h = harnessWithAdapters({ insightRoute: QWEN_INSIGHT });
  const task = createReplayTask(h.store);

  await withUpstream({
    qwen: [httpResponse(400, { error: { message: "Model Not Exist SYNTH-UPSTREAM-BODY-MARKER" } })],
    deepseek: [httpResponse(400, { error: { message: "Model Not Exist SYNTH-UPSTREAM-BODY-MARKER" } })],
  }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "failed");
    assert.equal(requests.qwen?.length, 1, "400 是确定性错误：只允许 1 次调用");
    assert.equal(requests.deepseek, undefined);
  });

  assert.deepEqual(h.clock.waits, [], "确定性错误零退避");
  assert.equal(h.store.get(task.id).status, "failed");
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.pushes.length, 0);

  // 日志：一次真实尝试一行，带上游状态与失败类别，便于统计「配置错配」
  assert.equal(h.log.rows.length, 1);
  const finish = h.log.rows[0].finish;
  assert.equal(finish.status, "error");
  assert.equal(finish.error.code, "MODEL_UNAVAILABLE");
  assert.equal(finish.error.upstreamStatus, 400);
  assert.equal(finish.error.failureClass, "deterministic");

  // 隐私：上游正文、快照素材不进失败原因、不进调用日志、不进控制台
  const allText = [
    h.store.getDecrypted(task.id, ["failureReason"]).failureReason,
    JSON.stringify(h.log.rows.map((row) => [row.entry, row.finish])),
    h.log.lines.join("\n"),
  ].join("\n");
  assert.ok(!allText.includes("SYNTH-UPSTREAM-BODY-MARKER"));
  assert.ok(!allText.includes("合成周期素材"), "快照素材不得进入任何日志");
});

test("A2-02 上游 401/403/404：同样只发 1 次且零退避（鉴权失败、模型不存在都是确定性错误）", async () => {
  // 401/403 归「鉴权失败」类，404 归「确定性拒绝」类；两者都不该重发
  for (const [status, failureClass] of [[401, "auth"], [403, "auth"], [404, "deterministic"]]) {
    const h = harnessWithAdapters({ insightRoute: QWEN_INSIGHT });
    const task = createReplayTask(h.store);
    await withUpstream({ qwen: [httpResponse(status, { error: { message: "x" } })] }, async (requests) => {
      assert.equal(await h.executor.run(task.id), "failed");
      assert.equal(requests.qwen?.length, 1, `上游 ${status} 只发 1 次`);
    });
    assert.deepEqual(h.clock.waits, [], `上游 ${status} 零退避`);
    assert.equal(h.quota.calls.release, 1);
    assert.equal(h.log.rows[0].finish.error.failureClass, failureClass);
  }
});

// ============================================================================
// A2-07（服务端部分）周期档位、结果信封与推送策略
// ============================================================================

test("A2-07 周/月/季/自定义周期：输出上限分档正确，结果信封的型别与引擎标识不变", async () => {
  const expected = { weekly: 4096, monthly: 8192, quarterly: 8192, custom: 8192 };
  for (const [periodType, maxTokens] of Object.entries(expected)) {
    const qwen = makeVendor("qwen", [VALID_INSIGHT]);
    const h = makeHarness({ vendors: { deepseek: makeVendor("deepseek"), qwen }, extras: { insightRoute: QWEN_INSIGHT } });
    const task = createReplayTask(h.store, { periodType });

    assert.equal(await h.executor.run(task.id), "completed", periodType);
    assert.equal(qwen.calls[0].maxTokens, maxTokens, `${periodType} 输出上限`);
    const result = JSON.parse(h.store.getDecrypted(task.id, ["result"]).result);
    assert.equal(result.kind, "period_replay");
    assert.equal(result.engine, "cloud-m2a-replay");
    assert.equal(result.output, VALID_INSIGHT);
  }
});

test("A2-07 推送策略：手动回放与规划发完成推送；后台摘要静默不推送", async () => {
  const deepseek = makeVendor("deepseek", [VALID_INSIGHT, VALID_DIGEST, VALID_PLAN]);
  const h = makeHarness({ vendors: { deepseek } });

  const replay = createReplayTask(h.store);
  assert.equal(await h.executor.run(replay.id), "completed");
  const digest = createDigestTask(h.store);
  assert.equal(await h.executor.run(digest.id), "completed");
  const plan = createPlanTask(h.store);
  assert.equal(await h.executor.run(plan.id), "completed");

  assert.deepEqual(h.pushes.map((push) => push.custom), [
    { taskId: replay.id, taskType: "period_replay" },
    { taskId: plan.id, taskType: "context_plan" },
  ]);
  for (const [task, kind, engine] of [
    [digest, "replay_digest", "cloud-digest"],
    [plan, "context_plan", "cloud-m2-context-plan"],
  ]) {
    const result = JSON.parse(h.store.getDecrypted(task.id, ["result"]).result);
    assert.equal(result.kind, kind);
    assert.equal(result.engine, engine);
  }
});

// ============================================================================
// A1（云任务模块内）日志隐私：合成标记不进任何诊断日志
// ============================================================================

test("A1 云任务日志：素材、模型输出、上游正文里的合成标记不进调用日志与控制台；标记确实进入了业务输入", async () => {
  const marker = `SYNTH-MARK-${Date.now().toString(36)}`;
  const qwen = makeVendor("qwen", [`不是 JSON 的坏输出 ${marker}`, VALID_INSIGHT]);
  const h = makeHarness({
    vendors: { deepseek: makeVendor("deepseek"), qwen },
    extras: { insightRoute: QWEN_INSIGHT },
  });
  // 标记放进快照素材（业务输入）
  const task = createReplayTask(h.store, { snapshot: JSON.stringify({ periodType: "weekly", summary: `素材 ${marker}` }) });

  assert.equal(await h.executor.run(task.id), "completed");
  // 对照：标记确实到达了供应商（业务输入未被鉴权层等提前拦掉，避免假绿）
  assert.ok(qwen.calls[0].messages.some((message) => String(message.content).includes(marker)));

  const allText = [JSON.stringify(h.log.rows.map((row) => [row.entry, row.finish])), h.log.lines.join("\n")].join("\n");
  assert.ok(!allText.includes(marker), "合成标记不得出现在调用日志或控制台日志");
  // 可诊断性不丢：仍能看出逻辑轮次与传输尝试序号（第 1 轮输出无效 → 第 2 轮修复）
  assert.deepEqual(
    h.log.rows.map((row) => `${row.finish.status}:round${row.entry.request.round}.attempt${row.entry.request.attempt}`),
    ["success:round1.attempt1", "success:round2.attempt1"],
  );
});
