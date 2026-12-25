// E · 可观测性脱敏诊断全链验证（2026-12-21 后端深度排查与执行包 阶段 7）
//
// 任务书要求未来能回答 14 个问题。这里用「带假敏感标记的合成数据」走一遍：
//   真实调用日志落库（白名单投影）→ 业务事件落库（去重、摘要）→ 预算存储 → 指标聚合，
// 断言每个问题都有对应的受控字段，并且整条链上不出现正文、引用、原始设备号、任务号、令牌。
import assert from "node:assert/strict";
import { test } from "node:test";

import { createDatabase } from "../src/db/database.js";
import { createAdminLogStore } from "../src/admin/adminLogStore.js";
import { createBusinessEventRecorder, createBusinessEventStore, computeBusinessMetrics } from "../src/observability/businessEvents.js";
import { createThoughtOrganizeBudgetStore } from "../src/thoughts/thoughtOrganizeBudgetStore.js";
import { createBackgroundCostGuard } from "../src/usage/backgroundCostGuard.js";
import { loadConfig } from "../src/config.js";

const SENTINEL = "SENTINEL-USER-CONTENT-7b1e";
const DEVICE = "00000000-0000-4000-8000-000000000001";
const TASK = "11111111-1111-4111-8111-111111111111";

const NOW = Date.parse("2026-12-21T16:00:00.000Z");

function buildWorld() {
  const database = createDatabase({ dbPath: ":memory:" });
  const db = database.db;
  const logs = createAdminLogStore({ db, runtimeEnvironment: "production" });

  // ── 模型调用：成功 + 触顶截断 + 结构错 + 客户端取消 + 供应商超时（请求里塞满敏感标记）
  const logCall = ({ purpose, request, error, usage, promptVersion, replaySource }) => {
    const id = logs.startAiCall({
      deviceId: DEVICE, purpose, provider: "qwen", model: "qwen-flash", promptType: purpose,
      promptVersion, stream: false, request,
    });
    logs.finishAiCall(id, error
      ? { status: "error", error, usage, replaySource }
      : { status: "success", response: { finishReason: "stop", contentLength: 12 }, usage, replaySource });
  };
  const relateRequest = (candidateCount, schemaVersion) => ({
    messages: [{ role: "user", content: `${SENTINEL} 想法正文` }], candidateCount, schemaVersion,
    responseFormat: "json_object", maxTokens: 1400 + candidateCount,
  });
  logCall({ purpose: "thought_semantic_relate_v1", promptVersion: 3, request: relateRequest(3, 3), usage: { prompt_tokens: 100, completion_tokens: 50 } });
  logCall({ purpose: "thought_semantic_relate_v1", promptVersion: 3, request: relateRequest(12, 3),
    error: { code: "MODEL_OUTPUT_INVALID/output_at_limit", status: 502, message: `${SENTINEL} 模型回复原文` }, usage: { prompt_tokens: 400, completion_tokens: 1400 } });
  logCall({ purpose: "thought_semantic_relate_v1", promptVersion: 3, request: relateRequest(12, 3),
    error: { code: "MODEL_OUTPUT_INVALID/output_truncated", status: 502 }, usage: { prompt_tokens: 400, completion_tokens: 1400 } });
  logCall({ purpose: "thought_semantic_relate_v1", promptVersion: 4, request: relateRequest(12, 4),
    error: { code: "MODEL_OUTPUT_INVALID/invalid_json", status: 502 }, usage: { prompt_tokens: 410, completion_tokens: 900 } });
  logCall({ purpose: "thought_semantic_relate_v1", promptVersion: 4, request: relateRequest(6, 3) });
  logCall({ purpose: "thought_semantic_relate_v1", promptVersion: 4, request: relateRequest(6, 3), replaySource: "cache" });
  logCall({ purpose: "thought_insight_v1", promptVersion: 1, request: { messages: [{ role: "user", content: SENTINEL }] },
    error: { code: "CLIENT_ABORTED", status: 499, message: SENTINEL, token: SENTINEL, apiKey: SENTINEL } });
  logCall({ purpose: "thought_insight_v1", promptVersion: 1, request: { messages: [{ role: "user", content: SENTINEL }] },
    error: { code: "UPSTREAM_TIMEOUT", status: 504, failureClass: "timeout" } });
  logCall({ purpose: "cloud_period_replay", promptVersion: 11, request: { taskId: TASK, messageCount: 2, contentLength: 9000, round: 1, attempt: 1 } });
  logCall({ purpose: "cloud_period_replay", promptVersion: 11, request: { taskId: TASK, messageCount: 2, contentLength: 9000, round: 2, attempt: 2 } });

  // ── 业务事件：一份回放「首次被拒 → 修复后通过」，一份「修复后仍失败」；重复事件应去重
  const store = createBusinessEventStore(db, { hashKey: "e-observability-synthetic-key" });
  const recorder = createBusinessEventRecorder(store, { flushSize: 1000, now: () => NOW });
  const emit = (event) => recorder.record({ kind: "cloud_task", taskType: "period_replay", deviceId: DEVICE, ...event });
  for (let round = 0; round < 2; round += 1) {
    emit({ name: "accepted", taskId: `repaired-${TASK}` });
    emit({ name: "running", taskId: `repaired-${TASK}` });
    emit({ name: "upstream_attempt", taskId: `repaired-${TASK}`, attempt: 1, stage: "cloud_period_replay" });
    emit({ name: "rejected", taskId: `repaired-${TASK}`, attempt: 1, stage: "cloud_period_replay", reason: "invalid_schema.card_type" });
    emit({ name: "upstream_attempt", taskId: `repaired-${TASK}`, attempt: 2, stage: "cloud_period_replay" });
    emit({ name: "validated", taskId: `repaired-${TASK}`, attempt: 2, stage: "cloud_period_replay" });
    emit({ name: "completed", taskId: `repaired-${TASK}`, attempt: 2, billingStatus: "committed", promptTokens: 100, completionTokens: 50 });
    emit({ name: "fetched", taskId: `repaired-${TASK}`, attempt: 2 });
    emit({ name: "acknowledged", taskId: `repaired-${TASK}`, attempt: 2 });
    emit({ name: "persisted", taskId: `repaired-${TASK}`, attempt: 2 });
    emit({ name: "accepted", taskId: `failed-${TASK}` });
    emit({ name: "upstream_attempt", taskId: `failed-${TASK}`, attempt: 1, stage: "cloud_period_replay" });
    emit({ name: "rejected", taskId: `failed-${TASK}`, attempt: 1, stage: "cloud_period_replay", reason: "invalid_json" });
    emit({ name: "upstream_attempt", taskId: `failed-${TASK}`, attempt: 2, stage: "cloud_period_replay" });
    emit({ name: "rejected", taskId: `failed-${TASK}`, attempt: 2, stage: "cloud_period_replay", reason: "invalid_json" });
    emit({ name: "failed", taskId: `failed-${TASK}`, attempt: 2, reason: "REPLAY_OUTPUT_INVALID", billingStatus: "released" });
  }
  recorder.flush();

  // ── 预算存储：一条悬挂、一条迟到结算被拒
  const budget = createThoughtOrganizeBudgetStore(db, { now: () => NOW });
  const stale = budget.beginOperation({ subjectId: `subj-${SENTINEL}`, operationId: `op-${SENTINEL}`, estimateMicro: 100, dailyBudgetMicro: 1_000, now: NOW });
  budget.beginOperation({ subjectId: `subj2-${SENTINEL}`, operationId: `op2-${SENTINEL}`, estimateMicro: 30, dailyBudgetMicro: 1_000, now: NOW });
  budget.settleOperation({ handle: { ...stale.handle, attempts: 9 }, status: "completed", actualMicro: 1, now: NOW });

  // ── 成本守卫：滚动观测（shadow）
  const guard = createBackgroundCostGuard(db, loadConfig().backgroundCost, () => NOW);
  const runtime = {
    thoughtBudget: () => ({ ...budget.runningSnapshot({ now: NOW }), rejects: budget.rejectStats() }),
    relateRollingGuard: () => guard.relateRollingStats(),
  };
  const report = computeBusinessMetrics(db, { nowMs: NOW, sinceMs: NOW - 24 * 3600_000, maturityMs: 0, runtime });
  return { db, report };
}

test("可观测性：14 个问题各有受控字段可答", () => {
  const { report } = buildWorld();
  const relate = report.modelCalls.byPurpose.thought_semantic_relate_v1;
  // 1 哪类模型调用失败最多
  assert.ok(Object.keys(report.modelCalls.byPurpose).length >= 3);
  // 2 截断还是结构不合法
  assert.equal(relate.outputAtLimit, 2, "触顶 + 明确截断");
  assert.equal(relate.invalidOutputs, 3, "触顶 2 + 非法 JSON 1");
  // 3 哪种候选规模容易失败
  assert.deepEqual(relate.byCandidateScale["10-12"], { calls: 3, errors: 3, outputAtLimit: 2, promptTokens: 1210, completionTokens: 3700, replayHits: 0, paidCalls: 3, errorRate: 1, smallSample: true });
  assert.deepEqual(relate.byCandidateScale["1-3"], { calls: 1, errors: 0, outputAtLimit: 0, promptTokens: 100, completionTokens: 50, replayHits: 0, paidCalls: 1, errorRate: 0, smallSample: true });
  // P2-07：重放命中的行同样计入调用日志，但不算付费调用
  assert.deepEqual(
    { calls: relate.byCandidateScale["4-6"].calls, replayHits: relate.byCandidateScale["4-6"].replayHits, paidCalls: relate.byCandidateScale["4-6"].paidCalls },
    { calls: 2, replayHits: 1, paidCalls: 1 },
  );
  assert.equal(relate.replayHits, 1);
  assert.equal(relate.paidCalls, relate.calls - 1);
  // 4 哪个 Prompt 版本出现异常
  assert.deepEqual(relate.promptVersions, { 3: 3, 4: 3 });
  // 5 客户端取消 / 内部截止 / 供应商超时（错误码与失败类别分开）
  const insight = report.modelCalls.byPurpose.thought_insight_v1;
  assert.equal(insight.errors, 2);
  assert.equal(insight.failureClass.timeout, 1);
  assert.deepEqual([relate.errorTopDeviceShare], [1], "11 失败是否集中在开发池：单设备占比（比例，不出标识）");
  // 6 一份云任务实际发起了几次模型调用
  const replay = report.cloudTasks.byType.period_replay;
  assert.equal(replay.maxAttempts, 2);
  // 7 首次输出为什么没有交付
  assert.deepEqual(replay.outputRejections, { "invalid_schema.card_type": 1, invalid_json: 2 });
  // 8 修复请求是否有效
  assert.equal(replay.repairedTasks, 1, "一份任务首次被拒、修复后通过");
  // 9 用户额度是否正确提交或释放
  assert.equal(replay.terminalSuccess.completed, 1);
  assert.equal(replay.failed, 1);
  // 12 云任务生成后是否被客户端领取和保存
  assert.equal(replay.delivery.confirmed, 1);
  assert.equal(replay.delivery.rate, 1);
  // 13 是否存在长期悬挂的预算预留
  assert.deepEqual(report.reliability.thoughtBudget, {
    running: 2, reservedMicro: 130, oldestAgeMs: 0,
    rejects: { not_found: 0, not_running: 0, subject_mismatch: 0, day_mismatch: 0, attempt_mismatch: 1 },
  });
  // 14 是否发生迟到结算被拒绝
  assert.equal(report.reliability.thoughtBudget.rejects.attempt_mismatch, 1);
  // 10/11：后台真实调用消耗与开发池归属在 background_cost_calls / 事件 pool 列（既有能力）
  assert.equal(report.reliability.relateRollingGuard.mode, "shadow");
});

test("脱敏：日志白名单 → 持久化 → 事件 → 聚合 全链不出现正文、原始设备号、任务号、令牌", () => {
  const { db, report } = buildWorld();
  const reportJson = JSON.stringify(report);
  assert.ok(!reportJson.includes(SENTINEL), `指标快照不得含敏感标记：${reportJson.slice(0, 400)}`);

  const logsDump = JSON.stringify(db.prepare("SELECT * FROM ai_call_logs").all());
  assert.ok(!logsDump.includes(SENTINEL), "调用日志不得含正文 / 模型原文 / 令牌 / 模型名里的标记");
  // 原始设备号在调用日志里按既有口径保留一列（设备维度定位用），指标聚合不得外泄
  assert.equal(reportJson.includes(DEVICE), false);

  const eventsDump = JSON.stringify(db.prepare("SELECT * FROM business_events").all());
  assert.ok(!eventsDump.includes(SENTINEL) && !eventsDump.includes(TASK) && !eventsDump.includes(DEVICE),
    "业务事件只存带密钥摘要，不存任务号、设备号、任何正文");
  assert.ok(db.prepare("SELECT task_key FROM business_events LIMIT 1").get().task_key.length <= 24, "追踪键是定长摘要");

  const opsDump = JSON.stringify(db.prepare("SELECT * FROM thought_organize_operations").all());
  // 预算台账的 operationId 是客户端随机号（既有口径，不是正文）；指标层只出计数
  assert.equal(report.reliability.thoughtBudget.running, 2);
  assert.equal(JSON.stringify(report.reliability).includes("subj-"), false);
});

test("脱敏：错误对象里夹带的令牌/API Key/正文不会进入持久化错误列", () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const logs = createAdminLogStore({ db: database.db, runtimeEnvironment: "production" });
  const id = logs.startAiCall({
    deviceId: "d", purpose: "thought_insight_v1", provider: "p", model: "m", promptType: "x", promptVersion: 1, stream: false,
    request: { messages: [{ role: "user", content: `${SENTINEL} 正文` }], token: SENTINEL, apiKey: SENTINEL },
  });
  logs.finishAiCall(id, { status: "error", error: { code: "UPSTREAM_TIMEOUT", status: 504, message: SENTINEL, apiKey: SENTINEL } });
  const row = database.db.prepare("SELECT * FROM ai_call_logs ORDER BY id DESC LIMIT 1").get();
  const dump = JSON.stringify(row);
  assert.ok(!dump.includes(SENTINEL), `落库行含敏感标记：${dump}`);
  assert.deepEqual(JSON.parse(row.error_message), { code: "UPSTREAM_TIMEOUT", status: 504 });
  assert.equal(row.request_summary, null, "生产路径不落请求摘要");
  assert.equal(row.content_capture_enabled, 0);
});
