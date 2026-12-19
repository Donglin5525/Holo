import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { loadConfig } from "../src/config.js";
import { createDatabase } from "../src/db/database.js";
import { verifyMigrations } from "../src/db/migrations.js";

/**
 * D1 / D2 的公共接线验收（2026-12-19 后端优化执行包，AI2 交付、AI1 接入）。
 * 只验证 AI1 负责的部分：迁移 #36、只读迁移校验、调度参数、关停句柄、指标里的调度器状态。
 * 调度与结算本身的行为由 AI2 的 cloud-task-scheduler / server-shutdown 测试覆盖。
 * 全部使用内存库与合成配置，不触发任何模型调用。
 */

// 云任务密钥必须是 32 字节的 base64（测试密钥，合成数据）
const TEST_KEY = randomBytes(32).toString("base64");

function adminHeaders() {
  return { "x-holo-admin-token": "d1-admin-token" };
}

test("D1 迁移 #36：新库的云任务表带 5 个调度列与可运行索引，默认值安全", () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const columns = new Map(
    database.db.prepare("PRAGMA table_info(agent_cloud_analysis_tasks)").all().map((column) => [column.name, column]),
  );
  for (const name of ["quota_mode", "claim_generation", "lease_until_ms", "attempt_count", "next_run_at_ms"]) {
    assert.ok(columns.has(name), `缺列 ${name}`);
  }
  assert.equal(columns.get("claim_generation").notnull, 1);
  assert.equal(columns.get("claim_generation").dflt_value, "0");
  assert.equal(columns.get("attempt_count").dflt_value, "0");
  assert.equal(columns.get("quota_mode").notnull, 0, "历史行额度模式允许未知");
  assert.equal(columns.get("lease_until_ms").notnull, 0, "历史在途行没有租约");
  const indexes = database.db
    .prepare("PRAGMA index_list(agent_cloud_analysis_tasks)")
    .all()
    .map((index) => index.name);
  assert.ok(indexes.includes("idx_cloud_analysis_runnable"));
  // 只增列：原有列与既有迁移不受影响
  for (const name of ["id", "device_id", "status", "question_ciphertext", "snapshot_ciphertext", "created_at_ms", "expires_at_ms", "stage"]) {
    assert.ok(columns.has(name), `既有列 ${name} 应保留`);
  }
});

test("D2 只读迁移校验：完整库通过；缺条目、校验和被改、多出未知条目都能指出", () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const fresh = verifyMigrations(database.db);
  assert.equal(fresh.ok, true);
  assert.equal(fresh.applied, fresh.expected);
  assert.equal(fresh.latestApplied >= 36, true);

  // 校验和被改（不同分支复用同一编号的典型后果）
  database.db.prepare("UPDATE schema_version SET checksum = 'tampered' WHERE migration_id = 36").run();
  assert.deepEqual(verifyMigrations(database.db).checksumMismatch, [36]);

  // 删掉一条已应用记录 → 缺失
  database.db.prepare("DELETE FROM schema_version WHERE migration_id = 35").run();
  const tampered = verifyMigrations(database.db);
  assert.deepEqual(tampered.missing, [35]);
  assert.equal(tampered.ok, false);

  // 多出代码里不认识的编号
  database.db.prepare("INSERT INTO schema_version (migration_id, description, checksum) VALUES (999, 'x', 'y')").run();
  assert.deepEqual(verifyMigrations(database.db).unknown, [999]);

  // 未初始化的库
  const blank = new (database.db.constructor)(":memory:");
  const uninitialized = verifyMigrations(blank);
  assert.equal(uninitialized.initialized, false);
  assert.equal(uninitialized.ok, false);
  assert.equal(uninitialized.applied, 0);
  blank.close();
});

test("D1 调度参数：环境变量只接受正数，未设置时不出现（用调度器默认值），代码覆盖优先", () => {
  const saved = {
    HOLO_CLOUD_TASK_MAX_CONCURRENT: process.env.HOLO_CLOUD_TASK_MAX_CONCURRENT,
    HOLO_CLOUD_TASK_MAX_PER_DEVICE: process.env.HOLO_CLOUD_TASK_MAX_PER_DEVICE,
    HOLO_CLOUD_TASK_LEASE_MS: process.env.HOLO_CLOUD_TASK_LEASE_MS,
    HOLO_CLOUD_TASK_MAX_ATTEMPTS: process.env.HOLO_CLOUD_TASK_MAX_ATTEMPTS,
  };
  const restore = (key, value) => {
    if (value === undefined) delete process.env[key];
    else process.env[key] = value;
  };
  try {
    for (const key of Object.keys(saved)) delete process.env[key];
    assert.deepEqual(loadConfig().cloudTaskScheduling, {}, "缺省不覆盖调度器内置值");

    process.env.HOLO_CLOUD_TASK_MAX_CONCURRENT = "3";
    process.env.HOLO_CLOUD_TASK_LEASE_MS = "60000";
    process.env.HOLO_CLOUD_TASK_MAX_PER_DEVICE = "0";
    process.env.HOLO_CLOUD_TASK_MAX_ATTEMPTS = "abc";
    assert.deepEqual(loadConfig().cloudTaskScheduling, { maxConcurrent: 3, leaseMs: 60000 }, "0 与非数被忽略");

    assert.deepEqual(
      loadConfig({ cloudTaskScheduling: { maxConcurrent: 5 } }).cloudTaskScheduling,
      { maxConcurrent: 5, leaseMs: 60000 },
      "代码覆盖优先于环境变量",
    );
  } finally {
    for (const [key, value] of Object.entries(saved)) restore(key, value);
  }
});

test("D2 关停句柄与调度器状态：关停后停止领取、可重复调用，指标能看出停止状态", async () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({
    database,
    auth: { enforceAppAttest: false, enforceDeviceSession: false },
    admin: { token: "d1-admin-token" },
    runtimeEnvironment: "test",
    cloudAnalysisEncryptionKey: TEST_KEY,
    cloudTaskScheduling: { maxConcurrent: 3, leaseMs: 45000 },
  });
  assert.equal(typeof app.cloudTaskShutdown, "function");

  const before = await (await app.request("/v1/admin/business-metrics", { headers: adminHeaders() })).json();
  assert.deepEqual(before.reliability.cloudScheduler, {
    running: 0, waiting: 0, stopping: false, maxConcurrent: 3, maxPerDevice: 1, leaseEnabled: true,
  });
  // 事件里不带任何任务号或设备号
  assert.equal(JSON.stringify(before).includes("task_key"), false);

  await app.cloudTaskShutdown({ timeoutMs: 50 });
  await app.cloudTaskShutdown({ timeoutMs: 50 });
  const after = await (await app.request("/v1/admin/business-metrics", { headers: adminHeaders() })).json();
  assert.equal(after.reliability.cloudScheduler.stopping, true, "关停后不再领取新任务");

  // 没有配置云任务密钥的应用不暴露关停句柄（没有执行器可关）
  const bare = createApp({ database: createDatabase({ dbPath: ":memory:" }), auth: { enforceAppAttest: false } });
  assert.equal(bare.cloudTaskShutdown, undefined);
  await bare.shutdown();
});

test("C2 灰度开关：默认关闭，只有环境变量显式为 true 才开启，代码覆盖优先", () => {
  const saved = process.env.HOLO_THOUGHT_EVIDENCE_SPANS_ENABLED;
  const restore = (value) => {
    if (value === undefined) delete process.env.HOLO_THOUGHT_EVIDENCE_SPANS_ENABLED;
    else process.env.HOLO_THOUGHT_EVIDENCE_SPANS_ENABLED = value;
  };
  try {
    delete process.env.HOLO_THOUGHT_EVIDENCE_SPANS_ENABLED;
    assert.deepEqual(loadConfig().thoughtEvidenceSpans, { enabled: false }, "缺省关闭");
    process.env.HOLO_THOUGHT_EVIDENCE_SPANS_ENABLED = "1";
    assert.equal(loadConfig().thoughtEvidenceSpans.enabled, false, "只认字面量 true");
    process.env.HOLO_THOUGHT_EVIDENCE_SPANS_ENABLED = "true";
    assert.equal(loadConfig().thoughtEvidenceSpans.enabled, true);
    assert.equal(loadConfig({ thoughtEvidenceSpans: { enabled: false } }).thoughtEvidenceSpans.enabled, false, "代码覆盖优先");
  } finally {
    restore(saved);
  }
  // 开关关闭时应用照常装配，语义关联路由行为不变
  const app = createApp({
    database: createDatabase({ dbPath: ":memory:" }),
    auth: { enforceAppAttest: false, enforceDeviceSession: false },
  });
  assert.equal(typeof app.thoughtRequestGate.admit, "function");
});

test("后台入口预读请求体后，下游路由仍能按原方式读到同一份请求体", async () => {
  // 入口中间件为了「有界读取」会先消费原始请求流，再把结果回填到框架的请求体缓存。
  // 这里锁定：下游用 context.req.json() 的路由（想法整理、一个发现等）拿到的内容与发送的一致。
  const seen = [];
  const app = createApp({
    database: createDatabase({ dbPath: ":memory:" }),
    auth: { enforceAppAttest: false, enforceDeviceSession: false },
    contentModeration: { isEnabled: () => true, moderate: async () => ({ passed: true }) },
    routes: { personal_context_extraction: { provider: "stub", model: "m", maxTokens: 100 } },
    providerOverrides: new Map([["stub", {
      async complete(request) {
        seen.push(request.messages.at(-1).content);
        return { choices: [{ message: { content: "{}" }, finish_reason: "stop" }], usage: { prompt_tokens: 10, completion_tokens: 1 } };
      },
    }]]),
  });
  const payload = { purpose: "personal_context_extraction", messages: [{ role: "user", content: "合成记忆片段" }], maxTokens: 100 };
  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: { "content-type": "application/json", "user-agent": "Holo/68 CFNetwork/test", "x-holo-device-id": "body-cache-device" },
    body: JSON.stringify(payload),
  });
  assert.equal(response.status, 200);
  assert.deepEqual(seen, ["合成记忆片段"], "下游拿到的请求体与发送的一致");

  // 超限请求在入口即被拒绝，且不会把整个请求体读进内存后才报错
  const huge = { ...payload, messages: [{ role: "user", content: "长".repeat(60_000) }] };
  const rejected = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: { "content-type": "application/json", "user-agent": "Holo/68 CFNetwork/test", "x-holo-device-id": "body-cache-device" },
    body: JSON.stringify(huge),
  });
  assert.equal(rejected.status, 413);
  assert.equal((await rejected.json()).error.code, "BACKGROUND_INPUT_TOO_LARGE");
  assert.equal(seen.length, 1, "超限请求没有到达模型");
});
