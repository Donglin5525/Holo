import assert from "node:assert/strict";
import { test } from "node:test";

import { createDatabase } from "../src/db/database.js";
import { computeBusinessMetrics, createBusinessEventRecorder, createBusinessEventStore } from "../src/observability/businessEvents.js";

// 2026-12-22 P2-06：云任务实时队列与历史交付统计分开算。
// 场景对应线上实例：发版窗口里只看到一个周期回放的取回/确认事件，完成发生在窗口之前，被误计成排队。

const HOUR = 3600 * 1000;
const DAY = 24 * HOUR;
const NOW = Date.parse("2026-12-22T10:00:00.000Z");

function makeDb() {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const recorder = createBusinessEventRecorder(createBusinessEventStore(db, { hashKey: "p2-06-synthetic" }), { now: () => new Date(NOW) });
  const emit = (events) => {
    for (const event of events) recorder.record({ kind: "cloud_task", taskType: "period_replay", ...event });
    recorder.flush();
  };
  const insertTask = ({ id, status, createdAtMs, type = "period_replay", attempts = 0, expiresAtMs = createdAtMs + 7 * DAY }) => {
    db.prepare(`INSERT INTO agent_cloud_analysis_tasks (id, device_id, status, created_at_ms, expires_at_ms, task_type, attempt_count)
                VALUES (?, ?, ?, ?, ?, ?, ?)`).run(id, `device-${id}`, status, createdAtMs, expiresAtMs, type, attempts);
  };
  const metrics = (sinceMs) => computeBusinessMetrics(db, { nowMs: NOW, sinceMs, maturityMs: DAY });
  return { db, emit, insertTask, metrics };
}

const QUEUE_KEYS = ["waiting", "running", "oldestWaitingMs"];
const queueOf = (report) => Object.fromEntries(QUEUE_KEYS.map((key) => [key, report.cloudTasks.queue[key]]));

test("主方案复现：窗口里只有取回/确认/保存时不再被算成排队；换窗口起点队列不变", () => {
  const { emit, metrics } = makeDb();
  emit([
    { name: "accepted", taskId: "fixture", occurredAtMs: NOW - 3 * HOUR },
    { name: "completed", taskId: "fixture", occurredAtMs: NOW - 2 * HOUR },
    { name: "fetched", taskId: "fixture", occurredAtMs: NOW + 1 },
    { name: "acknowledged", taskId: "fixture", occurredAtMs: NOW + 2 },
    { name: "persisted", taskId: "fixture", occurredAtMs: NOW + 3 },
  ]);
  const wide = metrics(NOW - 4 * HOUR);
  const narrow = metrics(NOW);
  assert.deepEqual(queueOf(wide), { waiting: 0, running: 0, oldestWaitingMs: 0 });
  assert.deepEqual(queueOf(narrow), { waiting: 0, running: 0, oldestWaitingMs: 0 }, "队列不得随报表起点变化");
  assert.equal(wide.cloudTasks.byType.period_replay?.completed ?? 0, 1, "宽窗口里完成事件在窗口内，计入漏斗");
  assert.equal(narrow.cloudTasks.byType.period_replay, undefined, "窄窗口里没有生命周期事件，不进漏斗");
  assert.deepEqual(narrow.cloudTasks.crossWindowReceipts, { tasks: 1, fetched: 1, acknowledged: 1, persisted: 1 }, "跨窗回执单独列出");
});

test("实时队列读任务表：排队与运行中分开、按类型分开，已完成的任务永远不会回到等待", () => {
  const { emit, insertTask, metrics } = makeDb();
  insertTask({ id: "q-old", status: "queued", createdAtMs: NOW - 50 * 60 * 1000, type: "deep_analysis" });
  insertTask({ id: "q-new", status: "uploading", createdAtMs: NOW - 10 * 60 * 1000 });
  insertTask({ id: "r-1", status: "running", createdAtMs: NOW - 30 * 60 * 1000 });
  insertTask({ id: "done", status: "completed", createdAtMs: NOW - 3 * DAY });
  insertTask({ id: "dead", status: "failed", createdAtMs: NOW - 1 });
  // 已完成任务只剩交付事件落在最近一小时的窗口里
  emit([
    { name: "fetched", taskId: "done", occurredAtMs: NOW - 20 * 60 * 1000 },
    { name: "persisted", taskId: "done", occurredAtMs: NOW - 10 * 60 * 60 * 1000 + 60 * 60 * 1000 },
  ]);
  for (const sinceMs of [NOW - 60 * 1000, NOW - HOUR, NOW - 7 * DAY, NOW - 90 * DAY]) {
    const report = metrics(sinceMs);
    assert.deepEqual(queueOf(report), { waiting: 2, running: 1, oldestWaitingMs: 50 * 60 * 1000 }, `窗口起点 ${new Date(sinceMs).toISOString()}`);
    assert.deepEqual(report.cloudTasks.queue.byType, { deep_analysis: { waiting: 1, running: 0 }, period_replay: { waiting: 1, running: 1 } });
    assert.equal(report.cloudTasks.queue.source, "task_table");
  }
});

test("历史漏斗按受理时间选任务：任务数与模型尝试次数分开，跨日窗口不重不漏", () => {
  const { insertTask, metrics } = makeDb();
  // 昨天受理的五个任务：2 成功（各重试 1 次）、1 失败（3 次尝试）、1 取消、1 仍在运行
  insertTask({ id: "a1", status: "completed", createdAtMs: NOW - 20 * HOUR, attempts: 2 });
  insertTask({ id: "a2", status: "completed", createdAtMs: NOW - 19 * HOUR, attempts: 2 });
  insertTask({ id: "a3", status: "failed", createdAtMs: NOW - 18 * HOUR, attempts: 3 });
  insertTask({ id: "a4", status: "cancelled", createdAtMs: NOW - 17 * HOUR, attempts: 1 });
  insertTask({ id: "a5", status: "running", createdAtMs: NOW - 16 * HOUR, attempts: 1 });
  // 窗口之外受理的：不计入本窗口
  insertTask({ id: "old", status: "completed", createdAtMs: NOW - 3 * DAY, attempts: 5 });
  insertTask({ id: "other-type", status: "completed", createdAtMs: NOW - 15 * HOUR, type: "deep_analysis", attempts: 1 });

  const lastDay = metrics(NOW - DAY).cloudTasks.accepted;
  assert.equal(lastDay.tasks, 6);
  assert.equal(lastDay.attempts, 10, "尝试次数是上游调用口径，不等于任务数");
  assert.deepEqual(lastDay.byType.period_replay, { accepted: 5, completed: 2, failed: 1, cancelled: 1, expired: 0, inProgress: 1, attempts: 9 });
  assert.deepEqual(lastDay.byType.deep_analysis, { accepted: 1, completed: 1, failed: 0, cancelled: 0, expired: 0, inProgress: 0, attempts: 1 });

  // 跨日：最近一天（跨过 UTC 零点）之外受理的任务 = 更早那一段，两段相加等于整段，不重不漏
  const lastDayCount = lastDay.tasks;
  const whole = metrics(NOW - 3 * DAY).cloudTasks.accepted.tasks;
  assert.equal(whole, 7);
  assert.equal(whole - lastDayCount, 1, "更早那一段只含受理于三天前的 old");
  assert.ok(metrics(NOW - 3 * DAY).cloudTasks.accepted.byType.period_replay.attempts >= lastDay.byType.period_replay.attempts);
});

test("重复确认、乱序与过期事件：交付计数按任务去重，终态不回退，过期任务计入过期", () => {
  const { emit, metrics } = makeDb();
  emit([
    { name: "accepted", taskId: "t", occurredAtMs: NOW - 30 * HOUR },
    { name: "persisted", taskId: "t", occurredAtMs: NOW - 5 * HOUR },   // 保存早于确认到达（乱序）
    { name: "acknowledged", taskId: "t", occurredAtMs: NOW - 4 * HOUR },
    { name: "acknowledged", taskId: "t", occurredAtMs: NOW - 3 * HOUR }, // 重复确认
    { name: "acknowledged", taskId: "t", occurredAtMs: NOW - 2 * HOUR },
    { name: "completed", taskId: "t", billingStatus: "committed", occurredAtMs: NOW - 25 * HOUR },
    { name: "accepted", taskId: "x", occurredAtMs: NOW - 40 * HOUR },
    { name: "expired", taskId: "x", occurredAtMs: NOW - 9 * HOUR },
    { name: "accepted", taskId: "y", occurredAtMs: NOW - 30 * HOUR },
    { name: "completed", taskId: "y", billingStatus: "committed", occurredAtMs: NOW - 25 * HOUR },
  ]);
  const report = metrics(NOW - 2 * DAY);
  const replay = report.cloudTasks.byType.period_replay;
  assert.equal(report.cloudTasks.tasks, 3, "漏斗按任务去重：t、x、y 各一个");
  assert.deepEqual(
    { matured: replay.delivery.matured, confirmed: replay.delivery.confirmed, acknowledged: replay.delivery.acknowledged, unknown: replay.delivery.unknown, rate: replay.delivery.rate },
    { matured: 2, confirmed: 1, acknowledged: 1, unknown: 1, rate: 0.5 },
    "重复确认只算一个任务；确认早于保存到达也按落库确认计",
  );
  assert.equal(replay.expired, 1);
  assert.equal(replay.completed, 2, "t 与 y 都完成；重复的确认事件不产生第二个完成任务");
});

test("旧客户端不上报回执：缺少回执只记「未知」，不判为丢失", () => {
  const { emit, metrics } = makeDb();
  emit([
    { name: "accepted", taskId: "silent", occurredAtMs: NOW - 30 * HOUR },
    { name: "completed", taskId: "silent", billingStatus: "committed", occurredAtMs: NOW - 26 * HOUR },
  ]);
  const report = metrics(NOW - 2 * DAY);
  const delivery = report.cloudTasks.byType.period_replay.delivery;
  assert.deepEqual({ matured: delivery.matured, confirmed: delivery.confirmed, unknown: delivery.unknown, discarded: delivery.discarded }, { matured: 1, confirmed: 0, unknown: 1, discarded: 0 });
  assert.equal(Object.keys(delivery).some((key) => /lost|missing/i.test(key)), false, "不得出现「丢失」口径");
  assert.equal(JSON.stringify(report.alerts).includes("silent"), false, "告警里不得出现任务标识");
});

test("窗口长于原始事件保留期时，标明交付统计只覆盖可追溯的那一段", () => {
  const { metrics } = makeDb();
  const long = metrics(NOW - 30 * DAY).cloudTasks;
  assert.equal(long.deliveryCoverage.complete, false);
  assert.equal(long.deliveryCoverage.fromMs, NOW - 7 * DAY);
  const short = metrics(NOW - 3 * DAY).cloudTasks;
  assert.equal(short.deliveryCoverage.complete, true);
});
