import assert from "node:assert/strict";
import { once } from "node:events";
import test from "node:test";
import {
  costMicroForUsage,
  normalizeUpstreamUsage,
  startThoughtModelDeadline,
} from "../src/thoughts/thoughtModelCall.js";

test("想法模型截止时间区分主动超时和请求取消", async (t) => {
  const client = new AbortController();
  const deadline = startThoughtModelDeadline(client.signal, 1);
  t.after(() => deadline.stop());

  await once(deadline.signal, "abort");
  assert.equal(deadline.signal.reason.name, "AbortError");
  assert.equal(deadline.timedOut, true);

  client.abort(new Error("客户端断开"));
  assert.equal(deadline.timedOut, false);
});

test("想法模型接受已取消的请求，结束后解除对客户端的监听", (t) => {
  const client = new AbortController();
  const deadline = startThoughtModelDeadline(client.signal, 60_000);
  t.after(() => deadline.stop());

  deadline.stop();
  const active = startThoughtModelDeadline(client.signal, 60_000);
  t.after(() => active.stop());

  client.abort(new Error("客户端断开"));
  assert.equal(deadline.signal.aborted, false);
  assert.equal(active.signal.reason.name, "AbortError");
  assert.equal(active.timedOut, false);

  const cancelled = startThoughtModelDeadline(client.signal, 60_000);
  t.after(() => cancelled.stop());
  assert.equal(cancelled.signal.reason.name, "AbortError");
  assert.equal(cancelled.timedOut, false);
});

test("想法模型用量解析保留有限 token 数字，按单次调用合计取整", () => {
  const usage = normalizeUpstreamUsage({ prompt_tokens: "1.5", completion_tokens: -0.5 });
  assert.deepEqual(usage, { inputTokens: 1.5, outputTokens: -0.5 });
  assert.deepEqual(normalizeUpstreamUsage({ prompt_tokens: Infinity }), {
    inputTokens: 0,
    outputTokens: 0,
  });
  assert.equal(costMicroForUsage(usage.inputTokens, usage.outputTokens, {
    inputPerMillionCNY: 2.5,
    outputPerMillionCNY: 1,
  }), 3);
});
