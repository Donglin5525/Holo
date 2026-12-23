import assert from "node:assert/strict";
import { test } from "node:test";
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { reconcileCosts } from "../scripts/cost-reconciliation.mjs";

// 2026-12-22 P2-10：成本对账——供应商成本与用户额度分开；未知用量单列，不按零成本计。

const HOUR = 3600 * 1000;
const NOW = Date.parse("2026-12-22T10:00:00.000Z");

function world() {
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({ database, auth: { enforceAppAttest: false } });
  const db = database.db;
  const call = db.prepare(`
    INSERT INTO ai_call_logs (device_id, call_type, purpose, provider, model, is_stream, error_message, duration_ms,
      prompt_tokens, completion_tokens, replay_source, created_at)
    VALUES (?, 'chat', ?, 'deepseek', 'm', 0, ?, ?, ?, ?, ?, ?)
  `);
  const at = (hoursAgo) => new Date(NOW - hoursAgo * HOUR).toISOString().slice(0, 19).replace("T", " ");
  const relate = "thought_semantic_relate_v3";
  call.run("d", relate, null, 900, 1000, 300, null, at(1));
  call.run("d", relate, null, 1100, 1200, 400, null, at(2));
  call.run("d", relate, JSON.stringify({ code: "MODEL_OUTPUT_INVALID", status: 502 }), 800, 900, 1400, null, at(3));
  call.run("d", relate, null, 5, null, null, "cache", at(4));        // 重放：不计费
  call.run("d", relate, null, 5, null, null, "cross_device", at(5)); // 重放：不计费
  call.run("d", relate, JSON.stringify({ code: "UPSTREAM_TIMEOUT", status: 504 }), 60_000, null, null, null, at(6)); // 失败且用量未知
  call.run("d", relate, JSON.stringify({ code: "QUOTA_EXCEEDED", status: 429 }), null, null, null, null, at(7));       // 上游前被拒：无费用
  call.run("d", "chat", null, 500, 500, 100, null, at(8));
  call.run("d", relate, null, 900, 5000, 5000, null, at(48 * 7)); // 窗口外

  const cost = db.prepare(`INSERT INTO background_cost_calls (id, subject, day, month, purpose, reserved_micro, charged_micro, created_at, pool) VALUES (?, ?, 'd', 'm', ?, ?, ?, ?, ?)`);
  cost.run("c1", "s1", relate, 100, 80, NOW - 2 * HOUR, "prod");
  cost.run("c2", "s1", relate, 100, null, NOW - 30 * 60 * 1000, "prod"); // 半小时前未结算：可能仍在跑
  cost.run("c3", "s1", relate, 100, null, NOW - 3 * HOUR, "prod");      // 3 小时未结算：用量未知
  cost.run("c4", "dev-subject", relate, 50, 40, NOW - 2 * HOUR, "dev");

  return { db, app, relate };
}

test("对账：付费、重放、失败、上游前被拒、用量未知分开计；每个有效结果的单位 token", () => {
  const { db, app, relate } = world();
  try {
    const report = reconcileCosts(db, { nowMs: NOW, hours: 24 });
    const entry = report.byPurpose[relate];
    assert.deepEqual(
      { calls: entry.calls, paidCalls: entry.paidCalls, succeeded: entry.succeeded, failed: entry.failed, rejectedBeforeUpstream: entry.rejectedBeforeUpstream, unknownUsage: entry.unknownUsage },
      { calls: 7, paidCalls: 5, succeeded: 2, failed: 2, rejectedBeforeUpstream: 1, unknownUsage: 1 },
    );
    assert.deepEqual(entry.replay, { cache: 1, inflight: 0, cross_device: 1, other: 0 });
    // 每交付一个有效结果消耗的 token（含失败尝试的花费）：(1000+1200+900)/2、(300+400+1400)/2
    assert.deepEqual(entry.tokensPerSuccess, { prompt: 1550, completion: 1050 });
    assert.equal(entry.unknownCost, true, "有用量未知的付费调用：不能按零成本计");
    assert.equal(report.byPurpose.chat.tokensPerSuccess.prompt, 500);
    assert.equal(Object.values(report.byPurpose).reduce((sum, item) => sum + item.calls, 0), 8, "窗口外的调用不计");
  } finally { app.shutdown?.(); }
});

test("对账：后台成本台账按池分开，预留 / 已结算 / 未结算 / 用量未知各自单列", () => {
  const { db, app } = world();
  try {
    const report = reconcileCosts(db, { nowMs: NOW, hours: 24 });
    assert.deepEqual(report.ledger.totals, {
      prod: { rows: 3, reservedMicro: 300, chargedMicro: 80, unsettledRows: 2, unknownUsageRows: 1 },
      dev: { rows: 1, reservedMicro: 50, chargedMicro: 40, unsettledRows: 0, unknownUsageRows: 0 },
    });
    assert.equal(report.totals.unknownLedgerRows, 1);
    assert.equal(report.totals.unknownCost, true);
    assert.equal(report.basis.quota.includes("不折算"), true, "用户额度是计费口径，不折算成成本");
  } finally { app.shutdown?.(); }
});

test("对账：没有未知用量时 unknownCost 为 false；--fail-on-unknown 退出码随之变化", () => {
  const dir = mkdtempSync(join(tmpdir(), "holo-cost-"));
  try {
    const database = createDatabase({ dbPath: join(dir, "cost.db") });
    const app = createApp({ database, auth: { enforceAppAttest: false } });
    app.shutdown?.();
    database.db.prepare(`INSERT INTO ai_call_logs (device_id, call_type, purpose, provider, model, is_stream, error_message, duration_ms, prompt_tokens, completion_tokens, created_at)
      VALUES ('d', 'chat', 'chat', 'p', 'm', 0, NULL, 100, 10, 5, datetime('now'))`).run();
    database.db.close();
    const script = new URL("../scripts/cost-reconciliation.mjs", import.meta.url).pathname;
    const clean = execFileSync("node", [script, "--db", join(dir, "cost.db"), "--fail-on-unknown"], { encoding: "utf8" });
    assert.match(clean, /用量未知 0/);
  } finally { rmSync(dir, { recursive: true, force: true }); }

  const { db, app } = world();
  try {
    const report = reconcileCosts(db, { nowMs: NOW, hours: 24 });
    assert.equal(report.totals.unknownCost, true);
  } finally { app.shutdown?.(); }
});
