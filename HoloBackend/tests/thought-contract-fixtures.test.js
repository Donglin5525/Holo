import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { generateThoughtContractFixtures, FIXTURE_GENERATOR_VERSION, SYNTHETIC } from "./fixtures/thoughtContractFixtures.js";

// 想法三接口的跨端契约响应夹具（2026-12-19，应 AI3 要求）：
// 客户端契约测试解码的是后端「真实产出」，本文件负责两件事——
//   1. 落盘的 thoughtContractResponses.json 与此刻实时生成的结果逐字节一致（防漂移）；
//   2. 夹具自身满足客户端解码依赖的性质（状态码、错误码格式、恢复时间的两种格式）。
// 全部合成输入。生成一次要建 28 个真实服务实例，所以整份只生成两次。

const onDisk = JSON.parse(readFileSync(new URL("./fixtures/thoughtContractResponses.json", import.meta.url), "utf8"));

test("防漂移：落盘夹具与实时生成的结果完全一致（后端响应形状一变即变红）", async () => {
  const fresh = await generateThoughtContractFixtures();
  assert.equal(fresh.generator, FIXTURE_GENERATOR_VERSION);
  assert.deepEqual(fresh, onDisk, "后端响应与落盘夹具不一致：请重跑 tests/fixtures/exportThoughtContractFixtures.mjs 并通知 AI3 同步客户端夹具");
  // 确定性：同一份代码连续生成两次结果相同（时间字段已归一化）
  assert.deepEqual(await generateThoughtContractFixtures(), fresh, "夹具生成必须确定，否则防漂移没有意义");
});

test("夹具性质：状态码与场景名一致；错误码是受控标识；429 带恢复时间与格式标注", () => {
  const entries = Object.entries(onDisk.fixtures);
  assert.equal(entries.length, 28);
  const seenStatus = new Set();
  for (const [id, fixture] of entries) {
    const expected = Number(id.split(".").at(-1));
    assert.equal(fixture.status, expected, id);
    seenStatus.add(fixture.status);
    assert.ok(fixture.path.startsWith("/v1/thoughts/"), id);
    assert.ok(typeof fixture.request === "object" || typeof fixture.request === "string", id);
    const error = fixture.body?.error;
    if (expected >= 400) {
      assert.ok(error, `${id} 应有 error 对象`);
      assert.match(error.code, /^[A-Z][A-Z0-9_]*(\/[a-z_]+)?$/, `${id} 错误码格式`);
      assert.equal(typeof error.message, "string");
      assert.ok(error.message.length > 0, `${id} message 是客户端兜底显示用的固定文案`);
      // 用户内容与上游原文不进 details：details 里只允许下面这些键
      for (const key of Object.keys(error)) {
        assert.ok(["code", "message", "reason", "scope", "resetAt", "dailyBudgetCNY"].includes(key), `${id} error 出现未约定的键 ${key}`);
      }
    } else {
      assert.equal(error, undefined, `${id} 成功响应不应带 error`);
    }
    if (error?.resetAt !== undefined) {
      assert.ok(["utc-millis", "shanghai-offset"].includes(fixture.resetAtFormat), `${id} 缺 resetAtFormat`);
      assert.equal(error.resetAt, onDisk.resetAtExamples[fixture.resetAtFormat], `${id} resetAt 应为固定示例值`);
    } else {
      assert.equal(fixture.resetAtFormat, undefined, `${id} 没有 resetAt 就不该标格式`);
    }
  }
  // 六类状态都有覆盖，客户端每条解码路径都有真实样例
  assert.deepEqual([...seenStatus].sort(), [200, 400, 409, 413, 426, 429, 502, 503]);
});

test("夹具性质：每种等待原因各有一条，恢复时间的两种 ISO 格式都出现", () => {
  const reasons = new Map();
  for (const [id, fixture] of Object.entries(onDisk.fixtures)) {
    const error = fixture.body?.error;
    if (fixture.status !== 429 || !error) continue;
    const key = error.code === "RATE_LIMITED" ? `RATE_LIMITED/${error.reason}${error.scope ? `/${error.scope}` : ""}` : error.code;
    reasons.set(key, id);
  }
  assert.deepEqual(
    [...reasons.keys()].sort(),
    // 业务桶在响应体里也是 reason=minute_limit，靠 scope 区分（带 admitted_ 前缀的名字只出现在服务端日志）
    ["BACKGROUND_BUDGET_EXCEEDED", "BACKGROUND_RETRY_DEFERRED", "BUDGET_EXCEEDED", "RATE_LIMITED/minute_limit/semantic_relate",
      "RATE_LIMITED/daily_limit", "RATE_LIMITED/invalid_request_limit", "RATE_LIMITED/minute_limit"].sort(),
  );
  const formats = new Set(Object.values(onDisk.fixtures).map((fixture) => fixture.resetAtFormat).filter(Boolean));
  assert.deepEqual([...formats].sort(), ["shanghai-offset", "utc-millis"]);
  // 日额度（明天恢复）与月额度（下月恢复）各有样例，客户端不得混为一谈
  assert.equal(onDisk.fixtures["brief.background_budget.subject_day.429"].body.error.scope, "subject_day");
  assert.equal(onDisk.fixtures["brief.background_budget.subject_month.429"].body.error.scope, "subject_month");
  assert.equal(onDisk.fixtures["relate.budget_exceeded.subject_day.429"].resetAtFormat, "shanghai-offset");
});

test("夹具性质：全部是合成输入，不含任何真实用户内容；v2 成题成员的位置由服务端计算", () => {
  const text = JSON.stringify(onDisk);
  for (const value of [SYNTHETIC.briefRequest.topic.title, SYNTHETIC.relateRequest.target.text, SYNTHETIC.nameV2Request.representatives[0].text]) {
    assert.ok(text.includes(value), "夹具里的输入应来自本文件的合成常量");
  }
  const topic = onDisk.fixtures["name.v2.topic.200"].body;
  assert.equal(topic.outcome, "topic");
  assert.deepEqual(topic.members.map((member) => member.rangeUTF16), [[0, 8], [0, 10], [0, 9]], "今天跑了五公里。/ 配速比上周快了一点。/ 下周想试试六公里。");
  const relate = onDisk.fixtures["relate.success.200"].body.decisions[0];
  assert.deepEqual(relate.rangeUTF16, [0, 15], "模型自报的 [0,16] 被服务端按原文长度纠正为 [0,15]");
});
