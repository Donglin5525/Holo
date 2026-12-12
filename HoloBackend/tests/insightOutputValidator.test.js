import assert from "node:assert/strict";
import { test } from "node:test";

import { checkInsightOutput } from "../src/agent/insightOutputValidator.js";

const ok = (cards = 1, summary = "一句话总结") => JSON.stringify({
  title: "标题",
  summary,
  cards: Array.from({ length: cards }, (_, i) => ({ id: `c${i}` })),
});

test("checkInsightOutput：合法输出 / 代码块 / 夹杂说明文字", () => {
  assert.deepEqual(checkInsightOutput(ok()), { ok: true });
  assert.deepEqual(checkInsightOutput("```json\n" + ok() + "\n```"), { ok: true });
  assert.deepEqual(checkInsightOutput("前言" + ok() + "后记"), { ok: true });
});

test("checkInsightOutput：空 / 非 JSON / 数组 / 缺字段 的失败原因分类", () => {
  assert.deepEqual(checkInsightOutput(""), { ok: false, reason: "empty" });
  assert.deepEqual(checkInsightOutput(null), { ok: false, reason: "empty" });
  assert.deepEqual(checkInsightOutput("这周不错"), { ok: false, reason: "invalid_json" });
  assert.deepEqual(checkInsightOutput("[1,2,3]"), { ok: false, reason: "invalid_json" });
  assert.deepEqual(checkInsightOutput(JSON.stringify({ title: "t" })), { ok: false, reason: "invalid_schema" });
  assert.deepEqual(checkInsightOutput(JSON.stringify({ title: " ", summary: "s", cards: [{}] })), { ok: false, reason: "invalid_schema" });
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
