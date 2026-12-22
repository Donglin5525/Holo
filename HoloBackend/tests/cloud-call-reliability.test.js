// AI2 · A2 云端调用可靠性（2026-12-19 后端优化执行包 A2.3 之 A2-03、A2-04、A2-05、A2-06 服务端部分）
//
// 覆盖：临时错误的有界重试（次数、退避、过期、取消）、输出修复上限、回放摘要的
// 后台预算（每次真实尝试唯一预留）、结果的领取/回执/取消语义。
// 错误分类用例走「真实供应商适配器 + 桩 fetch」，让上游状态→分类→重试决策整条链路
// 都跑真实代码。全部为合成样例，零外网连接。
import assert from "node:assert/strict";
import { test } from "node:test";

import {
  QWEN_INSIGHT,
  TEST_KEY,
  VALID_DIGEST,
  VALID_INSIGHT,
  adapter,
  completion,
  createDigestTask,
  createReplayTask,
  httpResponse,
  makeHarness,
  makeLogRecorder,
  makeQuotaLedger,
  makeVendor,
  makeClock,
  okCompletion,
  upstreamBusy,
  upstreamDrop,
  withUpstream,
} from "./fixtures/cloudTaskTestKit.js";
import { createBackgroundCostGuard } from "../src/usage/backgroundCostGuard.js";
import { createCloudAnalysisTaskStore } from "../src/agent/cloudAnalysisTaskStore.js";
import { createCloudAnalysisExecutor } from "../src/agent/cloudAnalysisExecutor.js";
import { createDatabase } from "../src/db/database.js";
import { injectServerPrompt } from "../src/prompts/serverPromptPolicy.js";
import { loadConfig } from "../src/config.js";

const harnessWithAdapters = (extras = {}, startMs) => makeHarness({
  vendors: { deepseek: adapter("deepseek"), qwen: adapter("qwen") },
  extras,
  startMs,
});

// ============================================================================
// A2-03 临时错误：次数有界、过期不重发、取消后不外发不推送
// ============================================================================

test("A2-03 503 后成功：共 2 次、退避 1 次、每次尝试各有日志、成功只扣一次额度", async () => {
  const h = harnessWithAdapters({ insightRoute: QWEN_INSIGHT });
  const task = createReplayTask(h.store);

  await withUpstream({ qwen: [upstreamBusy(), okCompletion(VALID_INSIGHT)] }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "completed");
    assert.equal(requests.qwen.length, 2);
  });

  assert.deepEqual(h.clock.waits, [1000], "首次失败后退避 1 秒再试");
  assert.equal(h.log.rows.length, 2);
  assert.equal(h.log.rows[0].finish.error.upstreamStatus, 503);
  assert.equal(h.log.rows[0].finish.error.failureClass, "transient");
  assert.equal(h.log.rows[1].finish.status, "success");
  assert.equal(h.quota.calls.commit, 1, "用户额度按任务计，不按尝试次数计");
  assert.equal(h.quota.calls.release, 0);
  assert.equal(h.pushes.length, 1);
});

test("A2-03 429：服务端要求等 1 小时 → 不等不重发；要求等 1 秒 → 等后重试成功", async () => {
  // (a) Retry-After 3600s 超出允许等待：直接失败，零退避
  const long = harnessWithAdapters({ insightRoute: QWEN_INSIGHT });
  const longTask = createReplayTask(long.store);
  await withUpstream({ qwen: [httpResponse(429, { error: { message: "rate" } }, { "retry-after": "3600" })] }, async (requests) => {
    assert.equal(await long.executor.run(longTask.id), "failed");
    assert.equal(requests.qwen.length, 1, "等待超限不得重发");
  });
  assert.deepEqual(long.clock.waits, []);
  assert.equal(long.log.rows[0].finish.error.upstreamStatus, 429);
  assert.equal(long.log.rows[0].finish.error.failureClass, "rate_limited");
  assert.equal(long.quota.calls.release, 1);

  // (b) Retry-After 1s 在允许范围内：等 1 秒后重试
  const short = harnessWithAdapters({ insightRoute: QWEN_INSIGHT });
  const shortTask = createReplayTask(short.store);
  await withUpstream({
    qwen: [httpResponse(429, { error: { message: "rate" } }, { "retry-after": "1" }), okCompletion(VALID_INSIGHT)],
  }, async (requests) => {
    assert.equal(await short.executor.run(shortTask.id), "completed");
    assert.equal(requests.qwen.length, 2);
  });
  assert.deepEqual(short.clock.waits, [1000]);
  assert.equal(short.quota.calls.commit, 1);
});

test("A2-03 连接中断：有限退避、总尝试有界、最后一次失败后不再空等", async () => {
  const h = harnessWithAdapters({ insightRoute: QWEN_INSIGHT });
  const task = createReplayTask(h.store);

  await withUpstream({ qwen: [upstreamDrop, upstreamDrop, upstreamDrop] }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "failed");
    assert.equal(requests.qwen.length, 3, "总传输尝试上限 3 次");
  });

  // 两次退避（1s、2s）；第 3 次失败后直接返回，不再多等 3 秒
  assert.deepEqual(h.clock.waits, [1000, 2000]);
  assert.equal(h.log.rows.length, 3);
  for (const row of h.log.rows) {
    assert.equal(row.finish.error.failureClass, "network");
  }
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.quota.calls.commit, 0);
});

test("A2-03 超时后用户取消：不再重发、不提交额度、不推送", async () => {
  const h = harnessWithAdapters({ insightRoute: { ...QWEN_INSIGHT, timeoutMs: 20 } });
  const task = createReplayTask(h.store);

  await withUpstream({
    // 上游收到请求后挂起；客户端超时中止的同时用户恰好点了取消
    qwen: [({ init }) => new Promise((_, reject) => {
      init.signal.addEventListener("abort", () => {
        h.store.cancel(task.id);
        reject(Object.assign(new Error("The operation was aborted"), { name: "AbortError" }));
      }, { once: true });
    })],
  }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "cancelled");
    assert.equal(requests.qwen.length, 1, "取消后不得重发");
  });

  assert.deepEqual(h.clock.waits, [], "取消后不再退避等待");
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.pushes.length, 0);
  assert.equal(h.store.get(task.id), null, "取消即整行销毁");
});

test("A2-03 任务过期：退避期间任务到期 → 不重发、销毁输入、释放额度", async () => {
  const start = Date.UTC(2026, 11, 19);
  const h = harnessWithAdapters({ insightRoute: QWEN_INSIGHT }, start);
  // 2026-12-22：回放对「到期前不够一次最短调用（15 秒）+ 收尾（8 秒）」的任务零外发；
  // 本用例验证的是「执行途中到期」，所以 TTL 给到能发出请求的长度，执行中再拨过到期线
  const task = h.store.create({ deviceId: "device-replay", question: "本月", taskType: "period_replay", now: start, ttlMs: 30_000 });
  h.store.attachSnapshot({ id: task.id, snapshot: JSON.stringify({ periodType: "weekly" }) });

  await withUpstream({
    qwen: [() => { h.clock.advance(60_000); return upstreamBusy(); }],
  }, async (requests) => {
    assert.equal(await h.executor.run(task.id), "expired");
    assert.equal(requests.qwen.length, 1, "已过期任务不得重发");
  });

  assert.deepEqual(h.clock.waits, []);
  assert.ok(h.store.isDataDestroyed(task.id), "过期即销毁输入密文");
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.pushes.length, 0);
});

test("A2-03 总预算：传输重试与输出修复共用 3 次真实请求上限，不得出现第 4 次", async () => {
  const responses = [() => { throw new Error("connection reset"); }, () => { throw new Error("connection reset"); }, "这不是 JSON"];
  const qwen = makeVendor("qwen", responses);
  const h = makeHarness({ vendors: { deepseek: makeVendor("deepseek"), qwen }, extras: { insightRoute: QWEN_INSIGHT } });

  assert.equal(await h.executor.run(createReplayTask(h.store).id), "failed");
  assert.equal(qwen.calls.length, 3, "跨传输重试与输出修复总计不超过 3 次真实请求");
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.quota.calls.commit, 0);
});

// ============================================================================
// A2-04 输出修复：最多 1 次、成功只扣一次、额度不足零外发
// ============================================================================

async function runReplay(responses, { allowed = true } = {}) {
  const qwen = makeVendor("qwen", responses);
  const quota = makeQuotaLedger({ allowed });
  const h = makeHarness({ vendors: { deepseek: makeVendor("deepseek"), qwen }, extras: { insightRoute: QWEN_INSIGHT, quotaLedger: quota } });
  // 额度记录器以传入的为准（夹具默认那个未被使用）
  const task = createReplayTask(h.store);
  const status = await h.executor.run(task.id);
  return { status, qwen, h: { ...h, quota }, task };
}

test("A2-04 首次坏 JSON 后有效：重试 1 次后 completed，只提交 1 次额度", async () => {
  const { status, qwen, h } = await runReplay(["这周你过得不错！", VALID_INSIGHT]);
  assert.equal(status, "completed");
  assert.equal(qwen.calls.length, 2);
  assert.equal(h.quota.calls.commit, 1);
  assert.equal(h.quota.calls.release, 0);
  assert.equal(h.log.rows.length, 2);
});

test("A2-04 两次无效输出：最多 2 次，failed、释放额度、不推送", async () => {
  const { status, qwen, h, task } = await runReplay(["不是 JSON", JSON.stringify({ title: "只有标题" })]);
  assert.equal(status, "failed");
  assert.equal(qwen.calls.length, 2);
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.pushes.length, 0);
  assert.ok(h.store.getDecrypted(task.id, ["failureReason"]).failureReason.length > 0);
});

test("A2-04 事实/结构不符（cards 为空）：修复 1 次仍不符 → 不交付、不扣额度", async () => {
  const bad = JSON.stringify({ title: "有标题", summary: "有摘要", cards: [] });
  const { status, qwen, h } = await runReplay([bad, bad]);
  assert.equal(status, "failed");
  assert.equal(qwen.calls.length, 2);
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.quota.calls.release, 1);
});

test("A2-04 额度不足：零外发、failed、失败原因说明额度、不产生调用日志", async () => {
  const { status, qwen, h, task } = await runReplay([VALID_INSIGHT], { allowed: false });
  assert.equal(status, "failed");
  assert.equal(qwen.calls.length, 0, "额度不足不得调用模型");
  assert.ok(h.store.getDecrypted(task.id, ["failureReason"]).failureReason.includes("额度"));
  assert.equal(h.log.rows.length, 0);
});

test("A2-04 修复轮之前被取消：不再付第二次模型费用，额度释放、不推送", async () => {
  let h;
  const qwen = makeVendor("qwen", [
    () => {
      h.store.cancel(h.taskId); // 第一次输出无效的同时用户取消
      return completion("不是 JSON");
    },
    VALID_INSIGHT,
  ]);
  h = makeHarness({ vendors: { deepseek: makeVendor("deepseek"), qwen }, extras: { insightRoute: QWEN_INSIGHT } });
  const task = createReplayTask(h.store);
  h.taskId = task.id;

  assert.equal(await h.executor.run(task.id), "cancelled");
  assert.equal(qwen.calls.length, 1, "取消后不得进入修复轮");
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.pushes.length, 0);
});

// ============================================================================
// A2-05 回放摘要的后台预算：每次真实尝试唯一预留；未发出的请求不收费；不动用户回放额度
// ============================================================================

const DIGEST_MATERIAL = JSON.stringify({ oldDigest: "7月", newReplay: { title: "8月回放" } });
const DIGEST_ROUTE = { provider: "qwen", model: "qwen3.7-flash", temperature: 0.2, maxTokens: 512, reasoningEffort: "low" };

function digestBudgetHarness(overrides = {}, extras = {}) {
  const database = createDatabase({ dbPath: ":memory:" });
  const store = createCloudAnalysisTaskStore(database.db, { encryptionKey: TEST_KEY });
  const clock = makeClock();
  const log = makeLogRecorder();
  const quota = makeQuotaLedger();
  const guard = createBackgroundCostGuard(
    database.db,
    loadConfig({ backgroundCost: overrides }).backgroundCost,
    clock.now,
  );
  const executor = createCloudAnalysisExecutor({
    taskStore: store,
    providers: new Map([["deepseek", adapter("deepseek")], ["qwen", adapter("qwen")]]),
    route: { provider: "deepseek", model: "deepseek-flash", temperature: 0.2, maxTokens: 1024 },
    providerRetries: 3,
    clock,
    log: log.push,
    aiCallLogger: log.logger,
    injectedQuestionTimeResolver: { resolveQuestionTime: async () => null },
    quotaLedger: quota,
    entitlementResolver: { resolve: () => ({ usageSubjectId: "subj-1", tier: "free" }) },
    backgroundBudget: { guard, entitlementStore: { get: () => null } },
    ...extras,
  });
  const ledgerRows = () => database.db
    .prepare("SELECT purpose, reserved_micro, charged_micro FROM background_cost_calls ORDER BY rowid")
    .all();
  return { store, executor, clock, log, quota, guard, ledgerRows, database };
}

test("A2-05 摘要预算：一次失败一次成功 → 两次真实尝试各有一笔预留；失败尝试缺 usage 按全额保留", async () => {
  const d = digestBudgetHarness({}, { digestRoute: DIGEST_ROUTE });
  const task = createDigestTask(d.store, DIGEST_MATERIAL);

  await withUpstream({ qwen: [upstreamBusy(), okCompletion(VALID_DIGEST)] }, async (requests) => {
    assert.equal(await d.executor.run(task.id), "completed");
    assert.equal(requests.qwen.length, 2);
  });

  const rows = d.ledgerRows();
  assert.equal(rows.length, 2, "每次真实请求唯一预留（不漏计）");
  assert.ok(rows.every((row) => row.purpose === "cloud_replay_digest"));
  assert.equal(rows[0].charged_micro, null, "失败尝试缺 usage：保留全额预留，不视为免费");
  assert.ok(rows[1].charged_micro > 0, "成功尝试按实际 usage 结算");
  // 摘要是后台静默维护：不消耗用户回放额度
  assert.equal(d.quota.calls.reserve.length, 0);
});

test("A2-05 摘要预算：成功但上游未返回 usage → 保留全额预留（保守口径，不当作免费）", async () => {
  const d = digestBudgetHarness({}, { digestRoute: DIGEST_ROUTE });
  const task = createDigestTask(d.store, DIGEST_MATERIAL);

  await withUpstream({
    qwen: [httpResponse(200, { choices: [{ index: 0, message: { role: "assistant", content: VALID_DIGEST }, finish_reason: "stop" }] })],
  }, async () => {
    assert.equal(await d.executor.run(task.id), "completed");
  });

  const rows = d.ledgerRows();
  assert.equal(rows.length, 1);
  assert.equal(rows[0].charged_micro, null);
});

test("A2-05 守卫拒绝：第二次尝试预算不足 → 不外发、任务 failed 且原因带错误码，不绕回直调", async () => {
  // 先用同一份请求算出一笔预留的金额，再把预算卡在「够 1 次、不够 2 次」
  const probeDb = createDatabase({ dbPath: ":memory:" }).db;
  const probe = createBackgroundCostGuard(probeDb, loadConfig().backgroundCost, Date.now);
  const digestMessages = [
    { role: "system", content: injectServerPrompt("replayDigest", [{ role: "user", content: DIGEST_MATERIAL }]).messages[0].content },
    { role: "user", content: DIGEST_MATERIAL },
  ];
  const probeId = probe.reserveDirect("probe-subject", { purpose: "cloud_replay_digest", messages: digestMessages, maxTokens: DIGEST_ROUTE.maxTokens });
  const reservedMicro = probeDb.prepare("SELECT reserved_micro FROM background_cost_calls WHERE id = ?").get(probeId).reserved_micro;
  const limitCny = (reservedMicro * 1.5) / 1_000_000;
  const limits = { dailyCNY: limitCny, monthlyCNY: limitCny, globalDailyCNY: limitCny, globalMonthlyCNY: limitCny };

  const d = digestBudgetHarness(limits, { digestRoute: DIGEST_ROUTE });
  const task = createDigestTask(d.store, DIGEST_MATERIAL);

  await withUpstream({ qwen: [upstreamBusy(), okCompletion(VALID_DIGEST)] }, async (requests) => {
    assert.equal(await d.executor.run(task.id), "failed");
    assert.equal(requests.qwen.length, 1, "预算拒绝后不得再外发");
  });

  // 只有一次退避（第一次 503 后的合法等待）；预算拒绝本身不是临时错误，不再追加等待
  assert.deepEqual(d.clock.waits, [1000]);
  assert.equal(d.ledgerRows().length, 1, "未发出的请求不收费");
  const reason = d.store.getDecrypted(task.id, ["failureReason"]).failureReason;
  assert.ok(reason.includes("BACKGROUND_BUDGET_EXCEEDED"), reason);
});

// ============================================================================
// A2-06（服务端部分）结果领取、回执与取消
// ============================================================================

test("A2-06 结果可重复领取直到回执；回执后不可再读；重复回执幂等", async () => {
  const qwen = makeVendor("qwen", [VALID_INSIGHT]);
  const h = makeHarness({ vendors: { deepseek: makeVendor("deepseek"), qwen }, extras: { insightRoute: QWEN_INSIGHT } });
  const task = createReplayTask(h.store);
  assert.equal(await h.executor.run(task.id), "completed");

  // GET 响应丢失后可重取：两次领取结果一致
  const first = h.store.getDecrypted(task.id, ["result"]).result;
  const second = h.store.getDecrypted(task.id, ["result"]).result;
  assert.equal(first, second);
  assert.equal(JSON.parse(first).output, VALID_INSIGHT);

  // 客户端落地后回执（ACK）：结果销毁，任务状态仍为 completed
  h.store.consumeResult(task.id);
  assert.equal(h.store.getDecrypted(task.id, ["result"]).result, null, "回执后结果不可再读");
  assert.equal(h.store.get(task.id).status, "completed");
  assert.equal(h.store.hasResult(task.id), false);

  // ACK 响应丢失后的重复回执：幂等、不抛错
  assert.doesNotThrow(() => h.store.consumeResult(task.id));
});

test("A2-06 排队中取消：不再领取、零外发", async () => {
  const qwen = makeVendor("qwen", [VALID_INSIGHT]);
  const h = makeHarness({ vendors: { deepseek: makeVendor("deepseek"), qwen }, extras: { insightRoute: QWEN_INSIGHT } });
  const task = createReplayTask(h.store);
  h.store.cancel(task.id);

  assert.equal(await h.executor.run(task.id), "missing");
  assert.equal(qwen.calls.length, 0);
});

test("A2-06 生成期间取消：结果不落库、不提交额度、不推送", async () => {
  let h;
  let taskId;
  const qwen = makeVendor("qwen", [() => {
    h.store.cancel(taskId); // 模型给出合法结果的同时用户取消
    return completion(VALID_INSIGHT);
  }]);
  h = makeHarness({ vendors: { deepseek: makeVendor("deepseek"), qwen }, extras: { insightRoute: QWEN_INSIGHT } });
  taskId = createReplayTask(h.store).id;

  assert.equal(await h.executor.run(taskId), "cancelled");
  assert.equal(h.store.get(taskId), null);
  assert.equal(h.quota.calls.release, 1);
  assert.equal(h.quota.calls.commit, 0);
  assert.equal(h.pushes.length, 0);
});

test("A2-06 领取后状态不可回退：同一任务重复触发 run 不会二次执行、二次扣额", async () => {
  const qwen = makeVendor("qwen", [VALID_INSIGHT, VALID_INSIGHT]);
  const h = makeHarness({ vendors: { deepseek: makeVendor("deepseek"), qwen }, extras: { insightRoute: QWEN_INSIGHT } });
  const task = createReplayTask(h.store);

  // 并发触发两次（模拟 PUT 与启动扫描同时唤醒同一任务）：领取只有一次，两次唤起都拿到同一最终状态
  const [a, b] = await Promise.all([h.executor.run(task.id), h.executor.run(task.id)]);
  assert.deepEqual([a, b], ["completed", "completed"], "重复唤起合并到同一次执行");
  assert.equal(qwen.calls.length, 1, "同一任务只执行一次");
  assert.equal(h.quota.calls.commit, 1);
  assert.equal(h.quota.calls.reserve.length, 1);
});
