import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import {
  computeBusinessMetrics,
  createBusinessEventRecorder,
  createBusinessEventStore,
  rollupBusinessEvents,
} from "../src/observability/businessEvents.js";

/**
 * C1 业务可观测性（2026-12-19 后端优化执行包 04 §C1）。
 * 全部使用合成数据与内存库：事件里不出现任何真实任务号、设备号或用户内容。
 */

const HOUR = 3600 * 1000;
const NOW = Date.parse("2026-12-19T04:00:00.000Z");

function makeRecorder(db, options = {}) {
  const store = createBusinessEventStore(db, { hashKey: "c1-synthetic-hash-key" });
  const recorder = createBusinessEventRecorder(store, { flushSize: 1000, ...options });
  // 未显式给出 kind / taskType 的事件默认按「周期回放云任务」记录
  const emit = (events) => {
    for (const event of events) recorder.record({ kind: "cloud_task", taskType: "period_replay", ...event });
    recorder.flush();
  };
  return { store, recorder, emit };
}

/** 任务书 §C1 验收：6 个任务的合成场景。 */
function acceptanceEvents(nowMs) {
  const at = (hoursAgo) => nowMs - hoursAgo * HOUR;
  const matured = at(30);
  return [
    // t1：成功并持久化，重试 1 次，GET 与 ACK 各 2 次（重复事件应被去重）
    { name: "accepted", taskId: "t1", occurredAtMs: at(31) },
    { name: "queued", taskId: "t1", occurredAtMs: at(31) },
    { name: "running", taskId: "t1", occurredAtMs: at(30.5) },
    { name: "upstream_attempt", taskId: "t1", attempt: 1, occurredAtMs: at(30.4) },
    { name: "upstream_attempt", taskId: "t1", attempt: 2, occurredAtMs: at(30.3) },
    { name: "validated", taskId: "t1", occurredAtMs: at(30.2) },
    { name: "completed", taskId: "t1", billingStatus: "committed", occurredAtMs: matured },
    { name: "fetched", taskId: "t1", occurredAtMs: at(29) },
    { name: "fetched", taskId: "t1", occurredAtMs: at(28) },
    { name: "acknowledged", taskId: "t1", occurredAtMs: at(28) },
    { name: "acknowledged", taskId: "t1", occurredAtMs: at(27) },
    { name: "persisted", taskId: "t1", occurredAtMs: at(27.5) },
    // t2：成功并持久化，无重试
    { name: "accepted", taskId: "t2", occurredAtMs: at(31) },
    { name: "queued", taskId: "t2", occurredAtMs: at(31) },
    { name: "running", taskId: "t2", occurredAtMs: at(30.5) },
    { name: "upstream_attempt", taskId: "t2", attempt: 1, occurredAtMs: at(30.4) },
    { name: "validated", taskId: "t2", occurredAtMs: at(30.2) },
    { name: "completed", taskId: "t2", billingStatus: "committed", occurredAtMs: matured },
    { name: "fetched", taskId: "t2", occurredAtMs: at(29) },
    { name: "persisted", taskId: "t2", occurredAtMs: at(29) },
    // t3：成功但未取回
    { name: "accepted", taskId: "t3", occurredAtMs: at(31) },
    { name: "queued", taskId: "t3", occurredAtMs: at(31) },
    { name: "running", taskId: "t3", occurredAtMs: at(30.5) },
    { name: "upstream_attempt", taskId: "t3", attempt: 1, occurredAtMs: at(30.4) },
    { name: "completed", taskId: "t3", billingStatus: "committed", occurredAtMs: matured },
    // t4：失败
    { name: "accepted", taskId: "t4", occurredAtMs: at(31) },
    { name: "queued", taskId: "t4", occurredAtMs: at(31) },
    { name: "running", taskId: "t4", occurredAtMs: at(30.5) },
    { name: "upstream_attempt", taskId: "t4", attempt: 1, occurredAtMs: at(30.4) },
    { name: "failed", taskId: "t4", reason: "upstream_error", billingStatus: "released", occurredAtMs: at(30.3) },
    // t5：取消
    { name: "accepted", taskId: "t5", occurredAtMs: at(20) },
    { name: "queued", taskId: "t5", occurredAtMs: at(20) },
    { name: "cancelled", taskId: "t5", occurredAtMs: at(19) },
    // t6：仍在排队
    { name: "accepted", taskId: "t6", occurredAtMs: at(2) },
    { name: "queued", taskId: "t6", occurredAtMs: at(2) },
  ];
}

test("C1 验收：6 个任务——终态成功率 3/4、成熟成功任务确认率 2/3、取消和排队各 1；重放事件不改变结果", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const { emit } = makeRecorder(db);
  // 任务表里 t6 此刻仍在排队：实时队列以任务表为准（P2-06）
  db.prepare(`INSERT INTO agent_cloud_analysis_tasks (id, device_id, status, created_at_ms, expires_at_ms, task_type)
              VALUES ('t6', 'device-t6', 'queued', ?, ?, 'period_replay')`).run(NOW - 2 * HOUR, NOW + 7 * 24 * HOUR);
  const events = acceptanceEvents(NOW);
  emit(events);
  const first = computeBusinessMetrics(db, { nowMs: NOW, sinceMs: NOW - 7 * 24 * HOUR, maturityMs: 24 * HOUR });

  assert.equal(first.cloudTasks.tasks, 6);
  const replay = first.cloudTasks.byType.period_replay;
  assert.equal(replay.completed, 3);
  assert.equal(replay.failed, 1);
  assert.equal(replay.cancelled, 1);
  assert.deepEqual(
    { completed: replay.terminalSuccess.completed, terminal: replay.terminalSuccess.terminal, rate: replay.terminalSuccess.rate },
    { completed: 3, terminal: 4, rate: 0.75 },
    "终态成功率 3/4（排队与取消不进分母）",
  );
  assert.equal(replay.terminalSuccess.smallSample, true, "样本不足 20，标注先看绝对数");
  assert.deepEqual(
    { matured: replay.delivery.matured, confirmed: replay.delivery.confirmed, rate: replay.delivery.rate },
    { matured: 3, confirmed: 2, rate: 0.6667 },
    "成熟成功任务的确认率 2/3",
  );
  assert.equal(replay.retriedTasks, 1);
  assert.equal(replay.maxAttempts, 2);
  // 实时队列来自任务表的真实状态（P2-06）：t6 对应一条仍在排队的任务
  assert.deepEqual(
    { waiting: first.cloudTasks.queue.waiting, running: first.cloudTasks.queue.running, oldestWaitingMs: first.cloudTasks.queue.oldestWaitingMs },
    { waiting: 1, running: 0, oldestWaitingMs: 2 * HOUR },
  );

  // 额外重放一遍全部事件：结果不变
  emit(events);
  const second = computeBusinessMetrics(db, { nowMs: NOW, sinceMs: NOW - 7 * 24 * HOUR, maturityMs: 24 * HOUR });
  assert.deepEqual(second.cloudTasks, first.cloudTasks);
  // 去重：t1 的 fetched / acknowledged 各发了 4 次（两轮 × 2），t2 的 fetched 发了 2 次，各只落 1 行
  const countOf = (name) => db.prepare("SELECT COUNT(*) AS n FROM business_events WHERE name = ?").get(name).n;
  assert.equal(countOf("fetched"), 2);
  assert.equal(countOf("acknowledged"), 1);
  assert.equal(countOf("accepted"), 6);
});
test("非法事件与队列满：不抛错、主流程继续，丢失与非法计数可见", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const { recorder } = makeRecorder(db, { maxQueue: 2 });
  let businessCalls = 0;
  const businessStep = () => { businessCalls += 1; };

  for (const bad of [null, undefined, "text", {}, { kind: "nope", name: "accepted" }, { kind: "cloud_task", name: "not_a_name" }]) {
    assert.equal(recorder.record(bad), false);
    businessStep();
  }
  assert.equal(recorder.record({ kind: "cloud_task", name: "accepted", taskId: "a" }), true);
  assert.equal(recorder.record({ kind: "cloud_task", name: "queued", taskId: "a" }), true);
  assert.equal(recorder.record({ kind: "cloud_task", name: "running", taskId: "a" }), false, "队列满时丢弃");
  businessStep();
  assert.equal(businessCalls, 7, "监控出口不影响业务步骤");
  assert.deepEqual(recorder.stats(), { recorded: 2, written: 0, dropped: 1, invalid: 6, flushFailures: 0, queued: 2 });
  recorder.flush();
  assert.equal(recorder.stats().written, 2);
});

test("不保存任务号与设备号原文：追踪关系用带密钥摘要，白名单外字段丢弃", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const { emit } = makeRecorder(db);
  emit([{
    kind: "cloud_task", name: "completed", taskId: "TASK-SECRET-123", deviceId: "DEVICE-SECRET-456",
    reason: "原因里有中文 SECRET", title: "SECRET-TITLE", attempt: -1, durationMs: "SECRET",
  }]);
  const rows = db.prepare("SELECT * FROM business_events").all();
  assert.equal(rows.length, 1);
  const serialized = JSON.stringify(rows);
  assert.equal(serialized.includes("SECRET"), false, "事件行不含任何原文片段");
  assert.notEqual(rows[0].task_key, "TASK-SECRET-123");
  assert.match(rows[0].task_key, /^[0-9a-f]{24}$/);
  assert.equal(rows[0].reason, null, "非受控枚举的原因被丢弃");
  assert.equal(rows[0].attempt, null);
  assert.equal(rows[0].duration_ms, null);
  assert.equal("title" in rows[0], false);
});

test("告警：重复扣额与通道错配为停止级，连续失败带设备集中标注，队列积压需连续两采样点增长", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const { emit } = makeRecorder(db);
  // 同一任务两次已提交计费（不同尝试序号，绕过去重）
  emit([
    { name: "accepted", taskId: "dup", occurredAtMs: NOW - HOUR },
    { name: "completed", taskId: "dup", attempt: 1, billingStatus: "committed", occurredAtMs: NOW - HOUR },
    { name: "completed", taskId: "dup", attempt: 2, billingStatus: "committed", occurredAtMs: NOW - HOUR },
    { name: "accepted", taskId: "stuck", occurredAtMs: NOW - 20 * 60 * 1000 },
    { name: "queued", taskId: "stuck", occurredAtMs: NOW - 20 * 60 * 1000 },
  ]);
  // 实时队列以任务表为准（P2-06）：stuck 此刻确实还在排队
  db.prepare(`INSERT INTO agent_cloud_analysis_tasks (id, device_id, status, created_at_ms, expires_at_ms, task_type)
              VALUES ('stuck', 'device-stuck', 'queued', ?, ?, 'period_replay')`).run(NOW - 20 * 60 * 1000, NOW + 7 * 24 * HOUR);
  const insertCall = db.prepare(`
    INSERT INTO ai_call_logs (device_id, purpose, provider, model, error_message, duration_ms, created_at)
    VALUES (?, ?, 'deepseek', 'qwen3.7-flash', ?, ?, datetime('now'))
  `);
  const errorJson = (extra) => JSON.stringify({ code: "UPSTREAM_ERROR", status: 502, ...extra });
  insertCall.run("dev-a", "cloud_period_replay", errorJson({ upstreamStatus: 400, failureClass: "deterministic" }), null);
  for (let index = 0; index < 3; index += 1) {
    insertCall.run("dev-a", "chat", errorJson({ failureClass: "transient" }), null);
  }
  insertCall.run("dev-a", "insight", null, 1200);
  db.prepare("INSERT INTO request_logs (method, path, status_code, duration_ms, created_at) VALUES ('POST', '/v1/thoughts/category-brief', 400, 12, datetime('now'))").run();
  db.prepare("INSERT INTO request_logs (method, path, status_code, duration_ms, created_at) VALUES ('POST', '/v1/thoughts/category-brief', 200, 400, datetime('now'))").run();

  const first = computeBusinessMetrics(db, { nowMs: NOW, sinceMs: NOW - 24 * HOUR });
  const alert = (name) => first.alerts.find((item) => item.name === name);
  assert.equal(alert("duplicate_charge").level, "stop");
  assert.equal(alert("route_mismatch").value, 1);
  assert.equal(alert("consecutive_failures").purpose, "chat");
  assert.equal(alert("consecutive_failures").deviceConcentrated, true, "三次失败来自同一设备");
  assert.equal(alert("queue_backlog").level, "info", "只有一个采样点时不升级");

  const second = computeBusinessMetrics(db, {
    nowMs: NOW, sinceMs: NOW - 24 * HOUR, runtime: { previousQueueWaiting: 0 },
  });
  assert.equal(second.alerts.find((item) => item.name === "queue_backlog").level, "warn", "等待数相对上一采样点增长");

  assert.deepEqual(first.http.byRoute["POST /v1/thoughts/category-brief"], { total: 2, ok: 1, clientError: 1, serverError: 0, cancelled: 0 });
  assert.equal(first.modelCalls.byPurpose.insight.p50Ms, 1200);
  assert.equal(first.modelCalls.byPurpose.cloud_period_replay.upstreamStatus["400"], 1);
});

test("回卷：过期原事件聚合成日汇总后删除，汇总不含追踪摘要", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const { emit } = makeRecorder(db);
  emit([
    { name: "accepted", taskId: "old-1", occurredAtMs: NOW - 10 * 24 * HOUR },
    { name: "accepted", taskId: "old-2", occurredAtMs: NOW - 10 * 24 * HOUR },
    { name: "failed", taskId: "old-1", reason: "upstream_error", occurredAtMs: NOW - 10 * 24 * HOUR },
    { name: "accepted", taskId: "new-1", occurredAtMs: NOW - HOUR },
  ]);
  const deleted = rollupBusinessEvents(db, { olderThanMs: NOW - 7 * 24 * HOUR });
  assert.equal(deleted, 3);
  assert.equal(db.prepare("SELECT COUNT(*) AS n FROM business_events").get().n, 1);
  const rollups = db.prepare("SELECT * FROM business_event_rollups ORDER BY name").all();
  assert.equal(rollups.reduce((sum, row) => sum + row.event_count, 0), 3);
  assert.equal(JSON.stringify(rollups).includes("task_key"), false);
  assert.equal(rollups.find((row) => row.name === "failed").reason, "upstream_error");
  // 再次回卷：无变化（可重复）
  assert.equal(rollupBusinessEvents(db, { olderThanMs: NOW - 7 * 24 * HOUR }), 0);
});

test("应用接线：记录器可写、守卫拒绝入事件、管理端只读接口受鉴权保护", async () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({
    database,
    auth: { enforceAppAttest: false, enforceDeviceSession: false },
    admin: { token: "c1-admin-token" },
    thoughtSemanticRelate: { enabled: true, privacyVerified: true },
    routes: { thought_category_brief_v1: { provider: "mock", model: "m", maxTokens: 600 } },
  });
  assert.equal(typeof app.businessEvents.record, "function");

  // 非法类别请求被守卫拒绝 → 记一条 thought_request / rejected
  const rejected = await app.request("/v1/thoughts/category-brief", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": "c1-device", "user-agent": "Holo/68 CFNetwork/1500.0.1 iPhone/26_0" },
    body: JSON.stringify({ schemaVersion: 1, operationId: "op-1", engineVersion: "v1", topic: { title: "标" }, members: [] }),
  });
  assert.equal(rejected.status, 400);
  app.businessEvents.flush();

  const denied = await app.request("/v1/admin/business-metrics");
  assert.equal(denied.status, 401);
  const response = await app.request("/v1/admin/business-metrics?hours=1", { headers: { "x-holo-admin-token": "c1-admin-token" } });
  assert.equal(response.status, 200);
  const report = await response.json();
  assert.equal(report.countingBasis.task, "deduplicated_task");
  assert.equal(report.thoughtRequests.total >= 1, true);
  assert.equal(report.thoughtRequests.byPlatform.ios >= 1, true, "平台来自 UA 的受控枚举");
  assert.equal(JSON.stringify(report).includes("c1-device"), false, "指标快照不含设备号");
  assert.ok(Array.isArray(report.alerts));
  await app.shutdown();
});

test("想法重复拒绝率：同主体同输入换操作号再发算重复，不同主体或不同输入不算；不保存输入原文", async () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({
    database,
    auth: { enforceAppAttest: false, enforceDeviceSession: false },
    admin: { token: "c1-admin-token" },
    thoughtSemanticRelate: { enabled: true, privacyVerified: true },
    routes: { thought_category_brief_v1: { provider: "mock", model: "m", maxTokens: 600 } },
  });
  const post = (device, body) => app.request("/v1/thoughts/category-brief", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": device, "user-agent": "Holo/68 CFNetwork/1500.0.1 iPhone/26_0" },
    body: JSON.stringify(body),
  });
  const bad = (operationId, title) => ({
    schemaVersion: 1, operationId, engineVersion: "v1", topic: { title }, members: [],
  });
  // 同一设备、同一份坏内容（标题相同），每次换新的操作号——客户端每拍都会这样重发
  for (const operationId of ["op-1", "op-2", "op-3"]) {
    assert.equal((await post("device-repeat", bad(operationId, "标"))).status, 400);
  }
  // 同一设备的另一份坏内容；另一台设备的同一份坏内容
  assert.equal((await post("device-repeat", bad("op-4", "别的标题"))).status, 400);
  assert.equal((await post("device-other", bad("op-5", "标"))).status, 400);
  app.businessEvents.flush();

  const rows = database.db.prepare("SELECT * FROM business_events WHERE kind = 'thought_request'").all();
  assert.equal(rows.length, 5);
  assert.equal(rows.filter((row) => row.input_key != null).length, 5, "每条拒绝都带输入摘要");
  assert.equal(rows.some((row) => JSON.stringify(row).includes("别的标题") || JSON.stringify(row).includes("device-repeat")), false, "不保存输入原文与设备号");

  const report = await (await app.request("/v1/admin/business-metrics", { headers: { "x-holo-admin-token": "c1-admin-token" } })).json();
  assert.deepEqual(
    { withInputKey: report.thoughtRequests.rejection.withInputKey, repeated: report.thoughtRequests.rejection.repeated, rate: report.thoughtRequests.rejection.repeatRate },
    { withInputKey: 5, repeated: 2, rate: 0.4 },
    "同主体同输入的 3 次里有 2 次是重复；另一份内容与另一台设备各算首次",
  );
  assert.equal(report.thoughtRequests.rejection.smallSample, true);
  assert.equal(report.thoughtRequests.rejection.byVersion["68"], 5);
  await app.shutdown();
});

test("每个完成任务消耗的 Token：按任务范围内上报的用量求均值，没有上报时为 0 而不是免费", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const { emit } = makeRecorder(db);
  emit([
    { name: "completed", taskId: "a", promptTokens: 1000, completionTokens: 100, occurredAtMs: NOW - HOUR },
    { name: "upstream_attempt", taskId: "a", attempt: 1, promptTokens: 900, completionTokens: 90, occurredAtMs: NOW - 2 * HOUR },
    { name: "completed", taskId: "b", occurredAtMs: NOW - HOUR },
    { name: "failed", taskId: "c", promptTokens: 500, completionTokens: 50, occurredAtMs: NOW - HOUR },
  ]);
  const report = computeBusinessMetrics(db, { nowMs: NOW, sinceMs: NOW - 24 * HOUR });
  // 口径是「任务范围内的全部尝试」：任务 a 的完成事件与它之前那次上游尝试都计入
  assert.deepEqual(report.cloudTasks.byType.period_replay.tokens, {
    prompt: 1900, completion: 190,
    perCompletedTask: { prompt: 950, completion: 95 },
  });
});

test("P2 只有落库可计确认，旧回执与无回执均未知，丢弃单列", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const { emit } = makeRecorder(db);
  ["persisted", "discarded", "acknowledged", null].forEach((result, i) => {
    const event = { taskId: "delivery-" + i, occurredAtMs: NOW - 30 * HOUR };
    emit([{ ...event, name: "completed" }]);
    if (result) emit([{ ...event, name: "acknowledged" }, { ...event, name: result }]);
  });
  const { delivery } = computeBusinessMetrics(db, { nowMs: NOW, sinceMs: NOW - 48 * HOUR }).cloudTasks.byType.period_replay;
  assert.deepEqual(delivery, {
    matured: 4, acknowledged: 3, confirmed: 1, confirmedByPersisted: 1, discarded: 1, unknown: 2, rate: 0.25,
  });
  db.close();
});

test("想法语义关联单候选降级计数在 businessEvents 中独立聚合且不计入重放命中", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const insert = db.prepare(`
    INSERT INTO ai_call_logs (device_id, call_type, purpose, provider, model, quote_downgrades, missing_decision_downgrades, duration_ms, created_at, replay_source)
    VALUES (?, 'chat', 'thought_semantic_relate_v1', 'qwen', 'qwen3.7-flash', ?, ?, 3200, ?, ?)
  `);
  const ts = new Date(NOW - HOUR).toISOString().replace("T", " ").slice(0, 19);
  insert.run("dev-1", 2, 1, ts, null);
  insert.run("dev-2", 1, null, ts, "upstream");
  // 重放命中不应重复累计降级数
  insert.run("dev-3", 5, 3, ts, "cache");
  const entry = computeBusinessMetrics(db, { nowMs: NOW, sinceMs: NOW - 24 * HOUR }).modelCalls.byPurpose.thought_semantic_relate_v1;
  assert.equal(entry.quoteDowngrades, 3);
  assert.equal(entry.missingDecisionDowngrades, 1);
  db.close();
});
