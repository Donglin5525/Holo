// 云端任务领取 / 回执生命周期夹具的防漂移（A2 客户端验收，2026-12-19）。
// Swift 契约测试解码的响应必须与后端当前产出一致（任务编号与时间戳归一后比对）。
// 不一致时重新运行 node scripts/export-replay-delivery-responses.mjs。维护者：AI3。
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import { buildReplayDeliveryResponses, normalizeReplayStep } from "./fixtures/exportReplayDeliveryResponses.mjs";

const fixture = JSON.parse(readFileSync(new URL("./fixtures/replay-delivery-responses.json", import.meta.url), "utf8"));

test("夹具防漂移：领取 / 回执生命周期的每一步与后端当前产出一致", async () => {
  const current = (await buildReplayDeliveryResponses()).map(normalizeReplayStep);
  const saved = fixture.steps.map(normalizeReplayStep);
  assert.deepEqual(current, saved, "与后端当前产出不一致——请重新运行 node scripts/export-replay-delivery-responses.mjs");
});

test("生命周期语义：回执后不可再取、重复回执幂等、取消后 404、失败原因不含上游正文", async () => {
  const byName = Object.fromEntries((await buildReplayDeliveryResponses()).map((step) => [step.name, step]));
  const parse = (name) => JSON.parse(byName[name].body);

  assert.equal(parse("replay_start").status, "uploading");
  assert.equal(parse("replay_snapshot_uploaded").status, "queued");
  assert.equal(parse("replay_completed_with_result").result.kind, "period_replay");
  assert.deepEqual(parse("replay_ack"), { ok: true });
  assert.equal(byName.replay_ack_repeated.status, 200, "重复回执仍成功");
  assert.equal(parse("replay_completed_after_ack").status, "completed");
  assert.equal(parse("replay_completed_after_ack").result, undefined, "回执后不再带 result");

  assert.equal(parse("replay_failed_upstream_400").status, "failed");
  assert.equal(parse("replay_failed_quota_exceeded").status, "failed");
  for (const name of ["replay_failed_upstream_400", "replay_failed_quota_exceeded"]) {
    assert.ok(parse(name).failureReason, `${name} 应有失败原因`);
    assert.ok(!byName[name].body.includes("SYNTH-UPSTREAM-BODY-MARKER"), `${name}：不得回显上游正文`);
  }
  assert.deepEqual(parse("replay_cancel"), { ok: true });
  assert.equal(byName.replay_get_after_cancel.status, 404);
  assert.equal(parse("digest_completed_with_result").result.kind, "replay_digest");
});
