// 跨端对拍（B3，2026-12-19）：Swift 实际编码的想法后台请求，交后端校验器逐条验证。
//
// 夹具真源：tests/fixtures/thought-requests-from-swift.json —— 由 iOS 测试
// HoloTests/Services/AI/SemanticV3/ThoughtRequestExportTests.swift 用 JSONEncoder 实际编码后写出，
// 不是手写。重跑：scripts/export-thought-requests-from-swift.sh
//
// 两端各自断言、写进同一份夹具的期望必须一致：
//   · 新逻辑编码的每个请求，后端校验器必须接受；
//   · 旧逻辑会发出的请求，后端必须拒绝——这就是历史上的 400。
//
// 维护者：AI3。校验器本身归 AI4。
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import { THOUGHT_REQUEST_KINDS } from "../src/thoughts/thoughtRequestGate.js";
import { rejectReasonOf, rejectFieldOf } from "../src/thoughts/requestRules.js";

const fixture = JSON.parse(readFileSync(new URL("./fixtures/thought-requests-from-swift.json", import.meta.url), "utf8"));
const validatorFor = (item) => {
  const kind = THOUGHT_REQUEST_KINDS[item.kind];
  assert.ok(kind, `夹具 ${item.name} 的 kind 不在后端请求种类里：${item.kind}`);
  return kind;
};

test("跨端对拍：Swift 新逻辑编码的每个请求，后端校验器都接受", () => {
  const accepted = fixture.cases.filter((item) => item.expect === "accept");
  assert.ok(accepted.length >= 10, `新逻辑产物应有至少 10 条，实际 ${accepted.length}`);
  for (const item of accepted) {
    const kind = validatorFor(item);
    assert.doesNotThrow(() => kind.validate(item.body), `${item.name}：后端应接受`);
    assert.ok(item.encodedBytes <= kind.maxBytes, `${item.name}：请求体应在上限内`);
  }
});

test("跨端对拍：Swift 旧逻辑会发出的请求，后端都拒绝（复现历史 400 的成因）", () => {
  const rejected = fixture.cases.filter((item) => item.expect === "reject");
  assert.ok(rejected.length >= 8, `旧逻辑产物应有至少 8 条，实际 ${rejected.length}`);
  const reasons = {};
  for (const item of rejected) {
    const kind = validatorFor(item);
    let reason = null;
    let field = null;
    assert.throws(() => kind.validate(item.body), `${item.name}：后端应拒绝`);
    try { kind.validate(item.body); } catch (error) { reason = rejectReasonOf(error); field = rejectFieldOf(error); }
    reasons[item.name] = `${reason} (${field})`;
  }
  // 每条旧产物都有明确的拒绝原因（固定枚举，不含内容）；输出供交接单引用
  console.log("[对拍] 旧逻辑产物被后端拒绝的原因：", JSON.stringify(reasons, null, 2));
});

test("跨端对拍：主题命名 v2 的整批字节预算与后端入口上限一致", () => {
  const kind = THOUGHT_REQUEST_KINDS.topic_name;
  const legacy = fixture.cases.find((item) => item.name === "name_v2_legacy_over_ingress_budget");
  const current = fixture.cases.find((item) => item.name === "name_v2_new_within_ingress_budget");
  assert.ok(legacy && current, "夹具应含 v2 的新旧两条元数据");
  // 后台入口上限 96 KiB（AI4-B2-接口约定 §10.6；在到达路由前的入口中间件生效）
  const ingressMaxBytes = 96 * 1024;
  assert.ok(legacy.encodedBytes > ingressMaxBytes, `旧逻辑整批 ${legacy.encodedBytes} 字节，应超过入口上限`);
  assert.ok(current.encodedBytes <= ingressMaxBytes, `新逻辑整批 ${current.encodedBytes} 字节，应在入口上限内`);
  assert.doesNotThrow(() => kind.validate(current.body), "新逻辑的 v2 请求同时满足协议校验");
  for (const representative of current.body.representatives) {
    assert.ok(representative.text.length > 0 && Buffer.byteLength(representative.text, "utf16le") / 2 <= 8000);
  }
});

test("夹具完整性：每条都有名称、种类与期望，且名称唯一", () => {
  const names = fixture.cases.map((item) => item.name);
  assert.equal(new Set(names).size, names.length, "夹具用例名不得重复");
  for (const item of fixture.cases) {
    assert.ok(["accept", "reject", "too_large", "within_budget"].includes(item.expect), `${item.name}: expect 非法`);
    assert.ok(Number.isInteger(item.encodedBytes) && item.encodedBytes > 0, `${item.name}: 缺 encodedBytes`);
    if (item.expect !== "too_large") assert.ok(item.body, `${item.name}: 缺请求体`);
  }
});
