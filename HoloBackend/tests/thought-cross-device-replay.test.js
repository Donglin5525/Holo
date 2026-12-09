import test from "node:test";
import assert from "node:assert/strict";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { createAppleDeviceLinkStore } from "../src/auth/appleDeviceLinkStore.js";
import {
  completionReplayKey,
  createCompletionReplayCache,
  replayAccountSubject,
} from "../src/usage/completionReplayCache.js";

// 想法语义结果跨设备复用（2026-12-09）：同一账号主体下，第二台设备请求同内容直接命中缓存，
// 不再调模型；不同账号永不互相命中；无 link 的设备退回按设备口径。

const request = { purpose: "thought_topic_name_v1", model: "m", messages: [{ role: "user", content: "同一段想法" }] };

// ───────── 主体解析：apple_sub → 购买 → 设备 ─────────

test("主体解析：有 apple link 用 apple_sub（压过购买）", () => {
  const links = { getAppleSub: (id) => (id === "d1" ? "sub-X" : null) };
  const entitlement = { originalTransactionId: "tx-1", environment: "Production" };
  assert.equal(replayAccountSubject({ deviceId: "d1", entitlement, appleDeviceLinkStore: links }), "apple:sub-X");
});

test("主体解析：无 link 有已验证购买 → 购买主体；都没有 → 设备", () => {
  const links = { getAppleSub: () => null };
  const entitlement = { originalTransactionId: "tx-1", environment: "Production" };
  assert.equal(
    replayAccountSubject({ deviceId: "d1", entitlement, appleDeviceLinkStore: links }),
    "purchase:Production:tx-1",
  );
  assert.equal(
    replayAccountSubject({ deviceId: "d1", entitlement: { originalTransactionId: null }, appleDeviceLinkStore: links }),
    "device:d1",
  );
  assert.equal(replayAccountSubject({ deviceId: "d1" }), "device:d1");
});

test("主体解析：iCloud 哈希排在 apple 之后、购买之前；格式非法的哈希被忽略", () => {
  const hint = "a".repeat(64);
  const entitlement = { originalTransactionId: "tx-1", environment: "Production" };
  const noLink = { getAppleSub: () => null };
  assert.equal(replayAccountSubject({ deviceId: "d1", entitlement, appleDeviceLinkStore: noLink, accountHint: hint }), `icloud:${hint}`);
  assert.equal(
    replayAccountSubject({ deviceId: "d1", entitlement, appleDeviceLinkStore: { getAppleSub: () => "sub-X" }, accountHint: hint }),
    "apple:sub-X",
  );
  for (const bad of ["xyz", "A".repeat(64), "a".repeat(63), "", null, undefined]) {
    assert.equal(replayAccountSubject({ deviceId: "d1", appleDeviceLinkStore: noLink, accountHint: bad }), "device:d1");
  }
});

// ───────── 键：账号隔离 + 内容字段全参与 ─────────

test("键：同主体不同设备相同；不同主体不同；无主体退回设备（与改前一致）", () => {
  const same1 = completionReplayKey({ deviceId: "d1", subject: "apple:X", request });
  const same2 = completionReplayKey({ deviceId: "d2", subject: "apple:X", request });
  const other = completionReplayKey({ deviceId: "d1", subject: "apple:Y", request });
  assert.equal(same1, same2);
  assert.notEqual(same1, other);
  assert.equal(
    completionReplayKey({ deviceId: "d1", request }),
    completionReplayKey({ deviceId: "d1", subject: "device:d1", request }),
  );
  assert.notEqual(
    completionReplayKey({ deviceId: "d1", request }),
    completionReplayKey({ deviceId: "d2", request }),
  );
});

test("键：任一影响输出的字段变化都不命中", () => {
  const base = completionReplayKey({ deviceId: "d1", subject: "apple:X", request });
  for (const patch of [
    { model: "m2" }, { temperature: 0.5 }, { maxTokens: 9 }, { reasoningEffort: "low" },
    { responseFormat: { type: "json_object" } }, { purpose: "thought_topic_summary_v1" },
    { messages: [{ role: "user", content: "另一段想法" }] },
  ]) {
    assert.notEqual(base, completionReplayKey({ deviceId: "d1", subject: "apple:X", request: { ...request, ...patch } }), JSON.stringify(patch));
  }
});

// ───────── 缓存来源标签 ─────────

test("缓存：另一台设备命中记 cross_device，同设备记 cache；不传 deviceId 沿用旧标签", async () => {
  const cache = createCompletionReplayCache();
  const key = completionReplayKey({ deviceId: "d1", subject: "apple:X", request });
  let calls = 0;
  const compute = async () => { calls++; return { v: 1 }; };
  assert.equal((await cache.run(key, compute, { deviceId: "d1" })).source, "upstream");
  assert.equal((await cache.run(key, compute, { deviceId: "d2" })).source, "cross_device");
  assert.equal((await cache.run(key, compute, { deviceId: "d1" })).source, "cache");
  assert.equal((await cache.run(key, compute)).source, "cache");
  assert.equal(calls, 1);
});

test("缓存：并发时另一设备合并进行中的调用记 cross_device，只调一次", async () => {
  const cache = createCompletionReplayCache();
  const key = completionReplayKey({ deviceId: "d1", subject: "apple:X", request });
  let calls = 0;
  const compute = async () => { calls++; await new Promise((r) => setTimeout(r, 20)); return { v: 1 }; };
  const [a, b] = await Promise.all([
    cache.run(key, compute, { deviceId: "d1" }),
    cache.run(key, compute, { deviceId: "d2" }),
  ]);
  assert.equal(a.source, "upstream");
  assert.equal(b.source, "cross_device");
  assert.equal(calls, 1);
});

// ───────── 端到端：topic-name ─────────

function makeApp() {
  const database = createDatabase({ dbPath: ":memory:" });
  const links = createAppleDeviceLinkStore(database.db);
  let calls = 0;
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    thoughtTopicInsight: { privacyVerified: true },
    appleDeviceLinkStore: links,
    providerOverrides: new Map([["stub", {
      async complete() {
        calls += 1;
        return {
          id: "c",
          choices: [{ index: 0, message: { role: "assistant", content: JSON.stringify({ name: "跑步训练" }) }, finish_reason: "stop" }],
          usage: { prompt_tokens: 100, completion_tokens: 30, total_tokens: 130 },
        };
      },
    }]]),
    routes: {
      thought_topic_name_v1: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 256 },
    },
  });
  return { app, db: database.db, links, calls: () => calls };
}

function nameBody(text = "备战半马，长距离拉练安排在周日早上。") {
  return {
    schemaVersion: 1,
    operationId: "op-" + Math.random().toString(36).slice(2, 12),
    engineVersion: "thought_semantic_v3.0",
    representatives: [
      { ref: "R0", text },
      { ref: "R1", text: "今早五公里配速六分半，比上月快了十五秒。" },
    ],
  };
}

function post(app, deviceId, body, accountHint = null) {
  return app.request("/v1/thoughts/topic-name", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": deviceId,
      ...(accountHint ? { "x-holo-account-hint": accountHint } : {}),
    },
    body: JSON.stringify(body),
  });
}

const replaySources = (db) =>
  db.prepare("SELECT device_id, replay_source FROM ai_call_logs WHERE purpose = 'thought_topic_name_v1' ORDER BY id").all();

test("端到端：同账号两台设备同内容 → 模型只调 1 次，日志记 cross_device 且预算不重复计", async () => {
  const { app, db, links, calls } = makeApp();
  links.link("iphone", "sub-X");
  links.link("mac", "sub-X");

  const first = await post(app, "iphone", nameBody());
  assert.equal(first.status, 200);
  const second = await post(app, "mac", nameBody());
  assert.equal(second.status, 200);
  const secondJSON = await second.json();
  assert.equal(secondJSON.name, "跑步训练");
  assert.equal(secondJSON.usage.inputTokens, 0); // 命中缓存不计模型用量/费用
  assert.equal(secondJSON.usage.estimatedCostCNY, 0);
  assert.equal(second.headers.get("x-holo-replay"), "cross_device");

  assert.equal(calls(), 1);
  assert.deepEqual(replaySources(db), [
    { device_id: "iphone", replay_source: null },
    { device_id: "mac", replay_source: "cross_device" },
  ]);
});

test("端到端：不同账号同内容 → 各调 1 次，不命中", async () => {
  const { app, links, calls } = makeApp();
  links.link("a-phone", "sub-X");
  links.link("b-phone", "sub-Y");
  await post(app, "a-phone", nameBody());
  const second = await post(app, "b-phone", nameBody());
  assert.equal(second.headers.get("x-holo-replay"), null);
  assert.equal(calls(), 2);
});

test("端到端：无 link 的两台设备 → 各调 1 次（与改前一致）", async () => {
  const { app, calls } = makeApp();
  await post(app, "d1", nameBody());
  await post(app, "d2", nameBody());
  assert.equal(calls(), 2);
});

test("端到端：同账号但内容不同 → 不命中", async () => {
  const { app, links, calls } = makeApp();
  links.link("iphone", "sub-X");
  links.link("mac", "sub-X");
  await post(app, "iphone", nameBody());
  await post(app, "mac", nameBody("完全不同的另一条想法片段。"));
  assert.equal(calls(), 2);
});

test("端到端：无 Apple 绑定，同 iCloud 哈希的两台设备 → 只调 1 次；不同哈希不命中", async () => {
  const { app, db, calls } = makeApp();
  const hintA = "a".repeat(64);
  const hintB = "b".repeat(64);
  await post(app, "iphone", nameBody(), hintA);
  const hit = await post(app, "mac", nameBody(), hintA);
  assert.equal(hit.headers.get("x-holo-replay"), "cross_device");
  assert.equal(calls(), 1);
  await post(app, "other", nameBody(), hintB);
  assert.equal(calls(), 2);
  assert.equal(replaySources(db).filter((r) => r.replay_source === "cross_device").length, 1);
});
