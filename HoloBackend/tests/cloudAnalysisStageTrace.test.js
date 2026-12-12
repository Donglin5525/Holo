import test from "node:test";
import assert from "node:assert/strict";
import Database from "better-sqlite3";
import { runMigrations } from "../src/db/migrations.js";
import { createCloudAnalysisTaskStore } from "../src/agent/cloudAnalysisTaskStore.js";

const TEST_KEY = Buffer.alloc(32, 7).toString("base64");

function makeStore() {
  const db = new Database(":memory:");
  runMigrations(db);
  return createCloudAnalysisTaskStore(db, { encryptionKey: TEST_KEY });
}

test("recordStageStep records ordered step trace and updates stage_revision", () => {
  const store = makeStore();
  const { id } = store.create({ deviceId: "dev-1", question: "近一个月支出趋势", now: 1_000 });
  assert.equal(store.attachSnapshot({ id, snapshot: "{}", now: 1_100 }), true);
  assert.equal(store.transition(id, "running", 1_200), true);

  assert.equal(store.recordStageStep(id, { stepId: "compute_facts", status: "running", now: 1_300 }), true);
  assert.equal(store.recordStageStep(id, { stepId: "compute_facts", status: "done", detail: "已整理 11 条事实指标", now: 2_500 }), true);
  assert.equal(store.recordStageStep(id, { stepId: "deep_analysis", status: "running", now: 2_600 }), true);

  const row = store.get(id);
  assert.equal(row.stage, "deep_analysis");
  assert.equal(row.stage_revision, 3);
  const trace = JSON.parse(row.stage_trace_json);
  assert.equal(trace.length, 2);
  assert.deepEqual(trace[0], {
    id: "compute_facts",
    status: "done",
    startedAt: 1_300,
    finishedAt: 2_500,
    detail: "已整理 11 条事实指标",
  });
  assert.deepEqual(trace[1], {
    id: "deep_analysis",
    status: "running",
    startedAt: 2_600,
    finishedAt: null,
    detail: null,
  });
});

test("fail marks currently running step as failed with finishedAt", () => {
  const store = makeStore();
  const { id } = store.create({ deviceId: "dev-2", question: "复盘三个月", now: 1_000 });
  store.attachSnapshot({ id, snapshot: "{}", now: 1_100 });
  store.transition(id, "running", 1_200);
  store.recordStageStep(id, { stepId: "read_memory", status: "done", now: 1_300 });
  store.recordStageStep(id, { stepId: "compute_facts", status: "running", now: 1_400 });

  assert.equal(store.fail({ id, reason: "连接超时", now: 5_000 }), true);

  const row = store.get(id);
  assert.equal(row.status, "failed");
  const trace = JSON.parse(row.stage_trace_json);
  assert.equal(trace[0].status, "done");
  assert.equal(trace[1].status, "failed");
  assert.equal(trace[1].finishedAt, 5_000);
});

test("complete closes any still-running step as done", () => {
  const store = makeStore();
  const { id } = store.create({ deviceId: "dev-3", question: "分析", now: 1_000 });
  store.attachSnapshot({ id, snapshot: "{}", now: 1_100 });
  store.transition(id, "running", 1_200);
  store.recordStageStep(id, { stepId: "finalize_report", status: "running", now: 3_000 });

  assert.equal(store.complete({ id, result: JSON.stringify({ title: "OK" }), now: 4_000 }), true);

  const row = store.get(id);
  assert.equal(row.status, "completed");
  const trace = JSON.parse(row.stage_trace_json);
  assert.equal(trace[0].status, "done");
  assert.equal(trace[0].finishedAt, 4_000);
});
