// 想法后台入口错误响应夹具的防漂移（B3，2026-12-19）：Swift 契约测试解码的响应
// 必须与后端当前产出逐条一致。不一致时重新运行 node scripts/export-thought-error-responses.mjs。
// 维护者：AI3。
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import { buildThoughtErrorResponses } from "./fixtures/exportThoughtErrorResponses.mjs";

const fixture = JSON.parse(readFileSync(new URL("./fixtures/thought-error-responses.json", import.meta.url), "utf8"));

test("夹具防漂移：想法后台入口的后端错误响应与当前产出逐条一致", async () => {
  const current = await buildThoughtErrorResponses();
  assert.equal(current.length, fixture.items.length, "响应条数变了——重新导出夹具");
  for (let index = 0; index < current.length; index += 1) {
    assert.deepEqual(current[index], fixture.items[index],
      `夹具 ${fixture.items[index].name} 与后端当前产出不一致——请重新运行 node scripts/export-thought-error-responses.mjs`);
  }
});

test("导出内容自洽：分钟限频的恢复时间落在当前分钟窗口的结束时刻", async () => {
  const current = await buildThoughtErrorResponses();
  const byName = Object.fromEntries(current.map((item) => [item.name, item]));
  const minute = JSON.parse(byName.rate_limited_minute_window.body).error;
  assert.equal(minute.reason, "minute_limit");
  assert.equal(Date.parse(minute.resetAt) % 60_000, 0, "resetAt 是整分钟边界");
  assert.ok(Date.parse(minute.resetAt) > Date.parse("2026-12-19T09:06:30.000Z"));
  const day = JSON.parse(byName.budget_subject_day.body).error;
  assert.equal(day.scope, "subject_day");
  assert.match(day.resetAt, /T00:00:00\+08:00$/, "日预算按上海自然日恢复");
  assert.equal(JSON.parse(byName.legacy_rate_limited.body).error.resetAt, undefined, "旧后端形状没有 resetAt");
});
