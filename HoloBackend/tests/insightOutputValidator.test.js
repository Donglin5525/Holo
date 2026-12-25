import assert from "node:assert/strict";
import { test } from "node:test";

import { checkInsightOutput, healthDataAvailable, insightRepairInstruction } from "../src/agent/insightOutputValidator.js";

const ok = (cards = 1, summary = "一句话总结") => JSON.stringify({
  title: "标题",
  suggestedQuestions: [],
  summary,
  cards: Array.from({ length: cards }, (_, i) => ({ id: `c${i}`, type: "overview", title: "概览", body: "合成正文", evidence: [] })),
});

test("checkInsightOutput：合法输出 / 代码块 / 夹杂说明文字", () => {
  assert.deepEqual(checkInsightOutput(ok()), { ok: true, output: ok() });
  assert.deepEqual(checkInsightOutput("```json\n" + ok() + "\n```"), { ok: true, output: ok() });
  assert.deepEqual(checkInsightOutput("前言" + ok() + "后记"), { ok: true, output: ok() });
});

test("checkInsightOutput：空 / 非 JSON / 数组 / 缺字段 的失败原因分类", () => {
  assert.deepEqual(checkInsightOutput(""), { ok: false, reason: "empty" });
  assert.deepEqual(checkInsightOutput(null), { ok: false, reason: "empty" });
  assert.deepEqual(checkInsightOutput("这周不错"), { ok: false, reason: "invalid_json" });
  assert.deepEqual(checkInsightOutput("[1,2,3]"), { ok: false, reason: "invalid_json" });
  assert.deepEqual(checkInsightOutput(JSON.stringify({ title: "t" })), { ok: false, reason: "invalid_schema", detail: "summary" });
  assert.deepEqual(checkInsightOutput(JSON.stringify({ title: " ", summary: "s", cards: [{}] })), { ok: false, reason: "invalid_schema", detail: "title" });
});

test("checkInsightOutput：卡片数边界 1~8、summary 240 字边界（按字符数）", () => {
  assert.equal(checkInsightOutput(ok(0)).ok, false);
  assert.equal(checkInsightOutput(ok(1)).ok, true);
  assert.equal(checkInsightOutput(ok(8)).ok, true);
  assert.equal(checkInsightOutput(ok(9)).ok, false);
  assert.equal(checkInsightOutput(ok(1, "字".repeat(240))).ok, true);
  assert.equal(checkInsightOutput(ok(1, "字".repeat(241))).ok, false);
  // emoji 是 2 个 UTF-16 码元但 1 个字符：240 个 emoji 应通过
  assert.equal(checkInsightOutput(ok(1, "😀".repeat(240))).ok, true);
});

test("旧输出补齐空列表，保留真实字段，拒绝不能解码的卡片", () => {
  const card = { id: "a", type: "habit", title: "打卡", body: "本周打卡两天" };
  const check = (fields, extra = {}) => checkInsightOutput(JSON.stringify({
    title: "回放", summary: "本周", cards: [{ ...card, ...fields }], ...extra,
  }));
  const fixed = JSON.parse(check({}).output);
  assert.deepEqual(fixed.suggestedQuestions, []);
  assert.deepEqual(fixed.cards, [{ ...card, evidence: [] }]);
  const evidence = [{ id: "e", label: "合成证据" }];
  assert.deepEqual(JSON.parse(check({ evidence }).output).cards[0].evidence, evidence);
  for (const bad of [{ type: "oops" }, { body: "" }, { evidence: [{}] }, { id: 1 }, { evidence: null },
    { memoryCandidate: {} }, { anomalySeverity: "bad" }, { suggestedQuestion: 8 }]) {
    assert.equal(check(bad).ok, false);
  }
  for (const extra of [{ suggestedQuestions: [3] }, { cards: [card, card] }, { usedMemoryIDs: 1 }]) {
    assert.equal(check({}, extra).ok, false);
  }
  assert.equal(check({}, { summary: "👨‍👩‍👧".repeat(240) }).ok, true);
});

test("healthDataAvailable：老客户端 0 次运动占位伪装成 partiallyAvailable 时必须判为不可用", () => {
  assert.equal(healthDataAvailable({
    dataAvailability: { kind: "partiallyAvailable", availableTypes: ["workout"], missingTypes: ["steps", "sleep", "stand"] },
    sleepDurationHours: null,
    stepCount: null,
    standHours: null,
    workoutMinutes: null,
    workoutSessionCount: 0,
    recordedDayCount: 2,
  }), false);
  assert.equal(healthDataAvailable({
    dataAvailability: { kind: "partiallyAvailable", availableTypes: ["steps"], missingTypes: ["sleep"] },
    stepCount: 8200,
    workoutSessionCount: 0,
  }), true);
  assert.equal(healthDataAvailable({
    dataAvailability: { kind: "fullyAvailable" },
    sleepDurationHours: 7.2,
    stepCount: 9000,
  }), true);
});

test("checkInsightOutput：拦截 evidence/正文泄露底层英文字段名并给出修复指令", () => {
  const leaked = JSON.stringify({
    title: "回放",
    summary: "本周概览",
    cards: [{
      id: "health_1",
      type: "overview",
      moduleHint: "health",
      title: "健康数据几乎空着",
      body: "本期仅运动数据可用",
      evidence: [{ id: "e1", label: "health dataAvailability: partiallyAvailable, recordedDayCount=2, workoutSessionCount=0" }],
    }],
  });
  const verdict = checkInsightOutput(leaked, { healthAvailable: true });
  assert.deepEqual(verdict, { ok: false, reason: "invalid_schema", detail: "card_leaked_internal_field" });
  assert.ok(insightRepairInstruction(verdict)?.includes("自然中文"));
});
