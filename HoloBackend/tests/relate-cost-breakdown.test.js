import assert from "node:assert/strict";
import { test } from "node:test";

import { createDatabase } from "../src/db/database.js";
import { computeBusinessMetrics } from "../src/observability/businessEvents.js";

// 2026-12-22 P2-07：想法关联的单位成本要按「候选规模 × 是否重放命中 × 是否拿到有效结果」拆开算。
// 重放命中没有新的上游费用，不能和真实发起的调用混在一起；失败的调用花了钱但没交付。

const NOW = Date.parse("2026-12-22T10:00:00.000Z");

function insertCall(db, { purpose, candidates, replay = null, error = null, prompt = 1000, completion = 300 }) {
  db.prepare(`
    INSERT INTO ai_call_logs (device_id, call_type, purpose, provider, model, is_stream, error_message,
      duration_ms, prompt_tokens, completion_tokens, candidate_count, replay_source, created_at)
    VALUES (?, 'chat', ?, 'deepseek', 'deepseek-flash', 0, ?, 900, ?, ?, ?, ?, ?)
  `).run(`device-${Math.random()}`, purpose, error, prompt, completion, candidates, replay,
    new Date(NOW - 3600 * 1000).toISOString().slice(0, 19).replace("T", " "));
}

test("重放命中不算付费调用；有效付费率与单位 token 成本按用途与候选规模分别给出", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const relate = "thought_semantic_relate_v3";
  // 4–6 候选：3 笔真实调用（2 成功 1 失败）+ 2 笔重放命中（不花钱）
  insertCall(db, { purpose: relate, candidates: 5 });
  insertCall(db, { purpose: relate, candidates: 4 });
  insertCall(db, { purpose: relate, candidates: 6, error: JSON.stringify({ code: "MODEL_OUTPUT_INVALID/output_truncated", status: 502 }), prompt: 1200, completion: 1400 });
  insertCall(db, { purpose: relate, candidates: 5, replay: "cross_device", prompt: null, completion: null });
  insertCall(db, { purpose: relate, candidates: 5, replay: "cache", prompt: null, completion: null });
  // 10–12 候选：2 笔真实调用全部失败
  insertCall(db, { purpose: relate, candidates: 12, error: JSON.stringify({ code: "MODEL_OUTPUT_INVALID/output_at_limit", status: 502 }), prompt: 2000, completion: 1900 });
  insertCall(db, { purpose: relate, candidates: 11, error: JSON.stringify({ code: "UPSTREAM_TIMEOUT", status: 504 }), prompt: 2000, completion: 0 });

  const report = computeBusinessMetrics(db, { nowMs: NOW, sinceMs: NOW - 24 * 3600 * 1000 });
  const entry = report.modelCalls.byPurpose[relate];
  assert.deepEqual(
    { calls: entry.calls, replayHits: entry.replayHits, paidCalls: entry.paidCalls, validPaidCalls: entry.validPaidCalls, validPaidRate: entry.validPaidRate },
    { calls: 7, replayHits: 2, paidCalls: 5, validPaidCalls: 2, validPaidRate: 0.4 },
  );
  assert.deepEqual(entry.replaySources, { cross_device: 1, cache: 1 });
  // 付费 token：1000+1000+1200+2000+2000 = 7200 输入，300+300+1400+1900+0 = 3900 输出；按 2 笔有效付费调用摊
  assert.deepEqual(entry.tokensPerValidPaidCall, { prompt: 3600, completion: 1950 });

  const mid = entry.byCandidateScale["4-6"];
  assert.deepEqual(
    { calls: mid.calls, replayHits: mid.replayHits, paidCalls: mid.paidCalls, errors: mid.errors, errorRate: mid.errorRate, smallSample: mid.smallSample },
    { calls: 5, replayHits: 2, paidCalls: 3, errors: 1, errorRate: 0.2, smallSample: true },
  );
  const large = entry.byCandidateScale["10-12"];
  assert.deepEqual({ calls: large.calls, paidCalls: large.paidCalls, errors: large.errors, outputAtLimit: large.outputAtLimit }, { calls: 2, paidCalls: 2, errors: 2, outputAtLimit: 1 });
  assert.equal(large.errorRate, 1);
});

test("没有调用或全部为重放命中时，比率与单位成本给 null 而不是 0 或除零", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  insertCall(db, { purpose: "thought_semantic_relate_v3", candidates: 2, replay: "cache", prompt: null, completion: null });
  const entry = computeBusinessMetrics(db, { nowMs: NOW, sinceMs: NOW - 3600 * 1000 }).modelCalls.byPurpose.thought_semantic_relate_v3;
  assert.deepEqual({ calls: entry.calls, paidCalls: entry.paidCalls, validPaidRate: entry.validPaidRate, tokensPerValidPaidCall: entry.tokensPerValidPaidCall },
    { calls: 1, paidCalls: 0, validPaidRate: null, tokensPerValidPaidCall: null });
});
