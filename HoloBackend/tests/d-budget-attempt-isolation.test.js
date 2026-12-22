// D · 想法内部预算与重启恢复（2026-12-21 后端深度排查与执行包 04-D）
//
// 锁定：
//   1) 旧尝试迟到不能结算新尝试的预算（复现.mjs 的场景：预留 100 → 91 秒后重开预留 100 → 旧尝试以 10 迟到）；
//   2) 追加预留 / 结算 / 失败释放都必须带调用开始时的句柄；迟到、重复、旧代次、主体不符一律不动账；
//   3) 结算撤销的是库内真实累计预留，不是回调里的估算；
//   4) 快速重启后未到 10 分钟阈值的悬挂预留，由有界、可重复、可停止的周期恢复收口；
//   5) 跨上海零点归原日、事务中断回滚、预算耗尽、旧库升级、重复启动、日账守恒。
// 全部合成数据、内存库与临时文件库，零外网。
import assert from "node:assert/strict";
import { test } from "node:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { createDatabase } from "../src/db/database.js";
import { createThoughtOrganizeBudgetStore } from "../src/thoughts/thoughtOrganizeBudgetStore.js";
import { startThoughtBudgetRecoveryTimer } from "../src/app.js";

const T0 = Date.UTC(2026, 11, 21, 2, 0, 0); // 2026-12-21 10:00 上海

/** 可推进的时钟 + 内存库 */
function harness({ start = T0 } = {}) {
  const database = createDatabase({ dbPath: ":memory:" });
  let time = start;
  const store = createThoughtOrganizeBudgetStore(database.db, { now: () => time });
  return {
    store, db: database.db,
    advance: (ms) => { time += ms; },
    set: (ms) => { time = ms; },
    now: () => time,
    row: (operationId) => database.db.prepare("SELECT * FROM thought_organize_operations WHERE operation_id = ?").get(operationId),
    day: (subjectId) => store.dailySnapshot(subjectId),
    rows: () => database.db.prepare("SELECT * FROM thought_organize_operations ORDER BY rowid").all(),
  };
}

const BEGIN = { subjectId: "subj", operationId: "sample", estimateMicro: 100, dailyBudgetMicro: 1_000 };

/**
 * 日账守恒（可由操作表推导的部分）：某主体某日的预留 = 该日所有运行中行的预留之和；两项非负。
 * 已计无法在重开后由操作表反推（一个 operationId 只保留最新一次尝试的行，旧尝试按上界转入已计），
 * 所以各用例对已计做精确断言。
 */
function assertConserved(h, subjectId = "subj") {
  const day = h.day(subjectId);
  const rows = h.rows().filter((row) => row.subject_id === subjectId && row.day_key === day.dayKey);
  const runningReserved = rows.filter((row) => row.status === "running").reduce((sum, row) => sum + row.reserved_micro, 0);
  assert.equal(day.reservedMicro, runningReserved, "预留 = 运行中行之和");
  assert.ok(day.reservedMicro >= 0 && day.committedMicro >= 0, "预留与已计非负");
}

// ────────────────────────── D1 迟到结算 ──────────────────────────

test("D1 旧尝试迟到结算新尝试：被拒绝、新尝试继续运行、原过期尝试按上界处理、新预留仍在（复现.mjs 场景）", () => {
  const h = harness();
  const old = h.store.beginOperation({ ...BEGIN, now: h.now() });
  assert.equal(old.allowed, true);
  assert.equal(old.attempts, 1);
  assert.ok(Object.isFrozen(old.handle), "句柄不可变");

  h.advance(91_000);
  const next = h.store.beginOperation({ ...BEGIN, now: h.now() });
  assert.equal(next.allowed, true);
  assert.equal(next.attempts, 2);
  assert.notEqual(next.handle, old.handle);

  // 旧尝试以实际 10 迟到结算
  const late = h.store.settleOperation({ handle: old.handle, status: "completed", actualMicro: 10, now: h.now() + 1_000 });
  assert.deepEqual(late, { ok: false, reason: "attempt_mismatch" });

  // 正确中间态：第 2 轮 running、已计 100（旧尝试按上界）、预留 100
  const row = h.row("sample");
  assert.equal(row.status, "running");
  assert.equal(row.attempts, 2);
  assert.equal(row.reserved_micro, 100);
  const day = h.day("subj");
  assert.equal(day.committedMicro, 100);
  assert.equal(day.reservedMicro, 100);
  assert.deepEqual(h.store.rejectStats().attempt_mismatch, 1);
  assertConserved(h);

  // 新尝试随后正常结算
  assert.deepEqual(h.store.settleOperation({ handle: next.handle, status: "completed", actualMicro: 30 }), { ok: true, settledMicro: 30 });
  assert.equal(h.day("subj").committedMicro, 130);
  assert.equal(h.day("subj").reservedMicro, 0);
  assertConserved(h);
});

test("D1 刚好 90 秒前后：89.999 秒仍在保护期 → in_progress；90 秒整可重开", () => {
  const h = harness();
  h.store.beginOperation({ ...BEGIN, now: h.now() });
  h.advance(89_999);
  assert.deepEqual(h.store.beginOperation({ ...BEGIN, now: h.now() }), { allowed: false, reason: "in_progress" });
  h.advance(1);
  const reopen = h.store.beginOperation({ ...BEGIN, now: h.now() });
  assert.equal(reopen.allowed, true);
  assert.equal(reopen.attempts, 2);
});

test("D1 迟到追加：旧句柄 reserveMore 被拒，新尝试的预留与行不变", () => {
  const h = harness();
  const old = h.store.beginOperation({ ...BEGIN, now: h.now() });
  h.advance(91_000);
  const next = h.store.beginOperation({ ...BEGIN, now: h.now() });
  const before = h.row("sample").reserved_micro;
  assert.deepEqual(h.store.reserveMore({ handle: old.handle, estimateMicro: 50, dailyBudgetMicro: 1_000 }), { ok: false, reason: "attempt_mismatch" });
  assert.equal(h.row("sample").reserved_micro, before);
  assert.equal(h.day("subj").reservedMicro, 100);
  // 新句柄追加成功：行与日账同步增加
  assert.deepEqual(h.store.reserveMore({ handle: next.handle, estimateMicro: 50, dailyBudgetMicro: 1_000 }), { ok: true });
  assert.equal(h.row("sample").reserved_micro, 150);
  assert.equal(h.day("subj").reservedMicro, 150);
  assertConserved(h);
});

test("D1 结算撤销库内真实累计预留，不信任回调里的估算；句柄带错的估算字段也无效果", () => {
  const h = harness();
  const begun = h.store.beginOperation({ ...BEGIN, estimateMicro: 100, now: h.now() });
  h.store.reserveMore({ handle: begun.handle, estimateMicro: 40, dailyBudgetMicro: 1_000 });
  // 即使调用方错误地传了 estimateMicro，存储层也按库内 140 撤销
  const result = h.store.settleOperation({ handle: begun.handle, status: "completed", actualMicro: 120, estimateMicro: 1 });
  assert.equal(result.settledMicro, 120);
  assert.equal(h.day("subj").reservedMicro, 0);
  assert.equal(h.day("subj").committedMicro, 120);
});

test("D1 同 ID 不同主体：旧主体的句柄动不了新主体的账；新主体的账落在新主体的日账", () => {
  const h = harness();
  const a = h.store.beginOperation({ ...BEGIN, subjectId: "A", now: h.now() });
  h.advance(91_000);
  const b = h.store.beginOperation({ ...BEGIN, subjectId: "B", now: h.now() });
  assert.equal(b.allowed, true);
  // A 的旧句柄：代次不符（且主体已是 B）
  assert.equal(h.store.settleOperation({ handle: a.handle, status: "completed", actualMicro: 10 }).ok, false);
  assert.equal(h.day("B").reservedMicro, 100);
  assert.equal(h.day("B").committedMicro, 0);
  // A 的日账：旧尝试已按上界转消耗
  assert.equal(h.day("A").committedMicro, 100);
  assert.equal(h.day("A").reservedMicro, 0);
  assert.deepEqual(h.store.settleOperation({ handle: b.handle, status: "completed", actualMicro: 20 }), { ok: true, settledMicro: 20 });
  assert.equal(h.day("B").committedMicro, 20);
  assert.equal(h.day("B").reservedMicro, 0);
  assert.equal(h.day("A").committedMicro, 100);
  assertConserved(h, "A");
  assertConserved(h, "B");
});

test("D1 伪造句柄：主体被改成别人 / 代次被改 → 拒绝且不动账", () => {
  const h = harness();
  const begun = h.store.beginOperation({ ...BEGIN, now: h.now() });
  const forgedSubject = { ...begun.handle, subjectId: "attacker" };
  assert.equal(h.store.settleOperation({ handle: forgedSubject, status: "completed", actualMicro: 0 }).ok, false);
  assert.equal(h.store.settleOperation({ handle: { ...begun.handle, attempts: 99 }, status: "completed", actualMicro: 0 }).ok, false);
  assert.equal(h.day("subj").reservedMicro, 100);
  assert.deepEqual(h.store.settleOperation({ handle: begun.handle, status: "completed", actualMicro: 100 }), { ok: true, settledMicro: 100 });
});

test("D1 重复回调幂等：第二次结算 not_running，账面不变", () => {
  const h = harness();
  const begun = h.store.beginOperation({ ...BEGIN, now: h.now() });
  assert.deepEqual(h.store.settleOperation({ handle: begun.handle, status: "completed", actualMicro: 60 }), { ok: true, settledMicro: 60 });
  const snapshot = h.day("subj");
  assert.deepEqual(h.store.settleOperation({ handle: begun.handle, status: "completed", actualMicro: 60 }), { ok: false, reason: "not_running" });
  assert.deepEqual(h.store.settleOperation({ handle: begun.handle, status: "failed", actualMicro: 0 }), { ok: false, reason: "not_running" });
  assert.deepEqual(h.store.reserveMore({ handle: begun.handle, estimateMicro: 10, dailyBudgetMicro: 1_000 }), { ok: false, reason: "not_running" });
  assert.deepEqual(h.day("subj"), snapshot);
  assert.deepEqual(h.store.rejectStats().not_running, 3);
});

test("D1 无句柄调用（旧接口）不再能写账：没有绕过保护的入口", () => {
  const h = harness();
  const begun = h.store.beginOperation({ ...BEGIN, now: h.now() });
  assert.equal(h.store.settleOperation({ operationId: "sample", estimateMicro: 100, actualMicro: 0, status: "completed" }).ok, false);
  assert.equal(h.store.reserveMore({ operationId: "sample", estimateMicro: 10, dailyBudgetMicro: 1_000 }).ok, false);
  assert.equal(h.row("sample").status, "running");
  assert.equal(h.day("subj").reservedMicro, 100);
  assert.deepEqual(h.store.settleOperation({ handle: begun.handle, status: "failed", actualMicro: 0 }), { ok: true, settledMicro: 0 });
});

test("D1 跨上海零点：结算归原日账，新一日不被污染", () => {
  // 2026-12-21 23:59 上海
  const beforeMidnight = Date.UTC(2026, 11, 21, 15, 59, 0);
  const h = harness({ start: beforeMidnight });
  const begun = h.store.beginOperation({ ...BEGIN, now: h.now() });
  assert.equal(begun.dayKey, "2026-12-21");
  h.advance(2 * 60_000); // 已过零点
  assert.equal(h.day("subj").dayKey, "2026-12-22");
  assert.deepEqual(h.store.settleOperation({ handle: begun.handle, status: "completed", actualMicro: 70, now: h.now() }), { ok: true, settledMicro: 70 });
  const days = h.db.prepare("SELECT day_key, committed_micro, reserved_micro FROM thought_organize_budget WHERE subject_id = 'subj' ORDER BY day_key").all();
  // 新一日没有产生任何预留，连行都不该出现
  assert.deepEqual(days, [{ day_key: "2026-12-21", committed_micro: 70, reserved_micro: 0 }]);
  // 跨日重开同一 operationId：旧日账的悬挂预留归旧日，新预留记新日
  const late = h.store.beginOperation({ ...BEGIN, estimateMicro: 50, now: h.now() });
  assert.equal(late.dayKey, "2026-12-22");
  assert.equal(h.store.settleOperation({ handle: begun.handle, status: "completed", actualMicro: 1 }).ok, false);
  assert.deepEqual(h.store.settleOperation({ handle: late.handle, status: "completed", actualMicro: 50 }), { ok: true, settledMicro: 50 });
  assert.deepEqual(h.db.prepare("SELECT day_key, committed_micro, reserved_micro FROM thought_organize_budget WHERE subject_id = 'subj' ORDER BY day_key").all(), [
    { day_key: "2026-12-21", committed_micro: 70, reserved_micro: 0 },
    { day_key: "2026-12-22", committed_micro: 50, reserved_micro: 0 },
  ]);
});

test("D1 事务中断回滚：日账已写、操作行写入失败 → 两边都不变，不半结算", () => {
  const h = harness();
  const begun = h.store.beginOperation({ ...BEGIN, now: h.now() });
  // 让操作行更新失败（模拟写入异常）：整笔事务回滚
  h.db.exec(`CREATE TRIGGER reject_settle BEFORE UPDATE ON thought_organize_operations
    WHEN NEW.status = 'completed' BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END;`);
  assert.throws(() => h.store.settleOperation({ handle: begun.handle, status: "completed", actualMicro: 10 }), /synthetic failure/);
  assert.equal(h.day("subj").reservedMicro, 100, "日账不得半结算");
  assert.equal(h.day("subj").committedMicro, 0);
  assert.equal(h.row("sample").status, "running");
  h.db.exec("DROP TRIGGER reject_settle");
  assert.deepEqual(h.store.settleOperation({ handle: begun.handle, status: "completed", actualMicro: 10 }), { ok: true, settledMicro: 10 });
  assertConserved(h);
});

test("D1 预算耗尽：begin 与 reserveMore 都按日上限拒绝；拒绝不产生预留", () => {
  const h = harness();
  const first = h.store.beginOperation({ ...BEGIN, estimateMicro: 700, dailyBudgetMicro: 1_000, now: h.now() });
  assert.equal(first.allowed, true);
  const second = h.store.beginOperation({ ...BEGIN, operationId: "other", estimateMicro: 400, dailyBudgetMicro: 1_000, now: h.now() });
  assert.equal(second.reason, "budget_exceeded");
  assert.ok(second.resetAt);
  assert.deepEqual(h.store.reserveMore({ handle: first.handle, estimateMicro: 400, dailyBudgetMicro: 1_000 }), { ok: false, reason: "budget_exceeded" });
  assert.equal(h.day("subj").reservedMicro, 700);
  assert.deepEqual(h.store.reserveMore({ handle: first.handle, estimateMicro: 300, dailyBudgetMicro: 1_000 }), { ok: true });
  assert.equal(h.day("subj").reservedMicro, 1_000);
  assert.equal(h.row("other"), undefined, "被拒的 begin 不留行");
});

// ────────────────────────── D2 重启恢复 ──────────────────────────

test("D2 快速重启后：1 分钟时未到阈值不恢复；到 10 分钟后周期扫描按上界收口", () => {
  const h = harness();
  h.store.beginOperation({ ...BEGIN, now: h.now() });
  assert.equal(h.store.recoverStale({ now: h.now() }), 0, "刚创建的不算悬挂");
  h.advance(60_000);
  assert.equal(h.store.recoverStale({ now: h.now() }), 0, "崩溃后 1 分钟重启：旧行还没到阈值");
  assert.deepEqual(h.store.runningSnapshot({ now: h.now() }), { running: 1, reservedMicro: 100, oldestAgeMs: 60_000 });
  h.advance(9 * 60_000 + 1_000);
  assert.equal(h.store.recoverStale({ now: h.now() }), 1);
  assert.equal(h.row("sample").status, "failed");
  assert.equal(h.day("subj").committedMicro, 100, "按上界计入");
  assert.equal(h.day("subj").reservedMicro, 0);
  assert.equal(h.store.recoverStale({ now: h.now() }), 0, "重复扫描无副作用");
  assert.deepEqual(h.store.runningSnapshot({ now: h.now() }), { running: 0, reservedMicro: 0, oldestAgeMs: 0 });
});

test("D2 批量上限：250 条悬挂，默认每次最多 200，两次扫完", () => {
  const h = harness();
  for (let i = 0; i < 250; i += 1) {
    h.store.beginOperation({ ...BEGIN, operationId: `op-${i}`, estimateMicro: 1, dailyBudgetMicro: 0, now: h.now() });
  }
  h.advance(11 * 60_000);
  assert.equal(h.store.recoverStale({ now: h.now() }), 200);
  assert.equal(h.store.runningSnapshot({ now: h.now() }).running, 50);
  assert.equal(h.store.recoverStale({ now: h.now() }), 50);
  assert.equal(h.store.runningSnapshot({ now: h.now() }).running, 0);
  assert.equal(h.day("subj").committedMicro, 250);
});

test("D2 恢复与新尝试交错：悬挂行被收口后同 ID 重开，后续扫描不碰新尝试", () => {
  const h = harness();
  const crashed = h.store.beginOperation({ ...BEGIN, now: h.now() });
  h.advance(11 * 60_000);
  assert.equal(h.store.recoverStale({ now: h.now() }), 1);
  const fresh = h.store.beginOperation({ ...BEGIN, now: h.now() });
  assert.equal(fresh.attempts, 2);
  h.advance(5 * 60_000);
  assert.equal(h.store.recoverStale({ now: h.now() }), 0, "新尝试未到阈值，不被回收");
  assert.equal(h.row("sample").status, "running");
  // 崩溃前的旧句柄迟到：仍然被拒（代次 1 vs 2）
  assert.equal(h.store.settleOperation({ handle: crashed.handle, status: "completed", actualMicro: 1 }).ok, false);
  assert.equal(h.day("subj").reservedMicro, 100);
  assert.equal(h.day("subj").committedMicro, 100);
});

test("D2 仍在有效执行的长任务：追加预留刷新 updated_at，不被周期恢复误收", () => {
  const h = harness();
  const begun = h.store.beginOperation({ ...BEGIN, estimateMicro: 10, dailyBudgetMicro: 1_000, now: h.now() });
  for (let minute = 0; minute < 25; minute += 1) {
    h.advance(60_000);
    assert.deepEqual(h.store.reserveMore({ handle: begun.handle, estimateMicro: 10, dailyBudgetMicro: 1_000, now: h.now() }), { ok: true });
    assert.equal(h.store.recoverStale({ now: h.now() }), 0, `第 ${minute + 1} 分钟不应被回收`);
  }
  assert.equal(h.row("sample").status, "running");
  assert.equal(h.day("subj").reservedMicro, 260);
});

test("D2 周期恢复定时器：低频调用 recoverStale、可停止、停止后不再触发", async () => {
  let calls = 0;
  const store = { recoverStale: () => { calls += 1; return 0; } };
  const timer = startThoughtBudgetRecoveryTimer(store, 10);
  await new Promise((resolve) => setTimeout(resolve, 60));
  timer.stop();
  const stopped = calls;
  assert.ok(stopped >= 2, `60ms 内应触发多次，实际 ${stopped}`);
  await new Promise((resolve) => setTimeout(resolve, 40));
  assert.equal(calls, stopped, "停止后不得再触发");
  // 无恢复能力的存储 / 非法间隔：返回空操作句柄，不抛错
  startThoughtBudgetRecoveryTimer({}, 10).stop();
  startThoughtBudgetRecoveryTimer(store, 0).stop();
});

test("D2 周期恢复吞掉存储层异常，不让定时器崩掉进程", async () => {
  let attempts = 0;
  const store = { recoverStale: () => { attempts += 1; throw new Error("synthetic db failure"); } };
  const timer = startThoughtBudgetRecoveryTimer(store, 10);
  await new Promise((resolve) => setTimeout(resolve, 35));
  timer.stop();
  assert.ok(attempts >= 2, "第一次抛错后仍继续调度");
});

// ────────────────────────── 旧库升级 ──────────────────────────

test("旧库升级：合成旧结构库（无索引、旧时间格式）打开即补索引、不丢旧数据、两次启动幂等", () => {
  const dir = mkdtempSync(join(tmpdir(), "holo-d-budget-"));
  try {
    const path = join(dir, "legacy.db");
    // 1) 用旧结构造库：与迁移前完全一致的建表语句，索引不存在
    const legacy = createDatabase({ dbPath: path });
    legacy.db.exec(`
      CREATE TABLE thought_organize_budget (
        subject_id TEXT NOT NULL, day_key TEXT NOT NULL,
        committed_micro INTEGER NOT NULL DEFAULT 0, reserved_micro INTEGER NOT NULL DEFAULT 0,
        updated_at TEXT NOT NULL DEFAULT (datetime('now')), PRIMARY KEY (subject_id, day_key));
      CREATE TABLE thought_organize_operations (
        operation_id TEXT PRIMARY KEY, subject_id TEXT NOT NULL, day_key TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'running', attempts INTEGER NOT NULL DEFAULT 1,
        reserved_micro INTEGER NOT NULL DEFAULT 0, committed_micro INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL DEFAULT (datetime('now')), updated_at TEXT NOT NULL DEFAULT (datetime('now')));
      INSERT INTO thought_organize_budget VALUES ('old-subj', '2026-12-20', 500, 300, datetime('now'));
      INSERT INTO thought_organize_operations (operation_id, subject_id, day_key, status, attempts, reserved_micro, committed_micro, updated_at)
        VALUES ('old-done', 'old-subj', '2026-12-20', 'completed', 1, 0, 500, datetime('now'));
      INSERT INTO thought_organize_operations (operation_id, subject_id, day_key, status, attempts, reserved_micro, committed_micro, updated_at)
        VALUES ('old-hanging', 'old-subj', '2026-12-20', 'running', 1, 300, 0, datetime('now', '-30 minutes'));
    `);
    legacy.db.close();

    // 2) 第一次「启动」：真实时钟；悬挂 30 分钟的旧行被启动扫描按上界收口
    const first = createDatabase({ dbPath: path });
    const store1 = createThoughtOrganizeBudgetStore(first.db);
    assert.equal(store1.recoverStale(), 1);
    const budget = first.db.prepare("SELECT committed_micro, reserved_micro FROM thought_organize_budget WHERE subject_id = 'old-subj' AND day_key = '2026-12-20'").get();
    assert.deepEqual(budget, { committed_micro: 800, reserved_micro: 0 });
    const done = first.db.prepare("SELECT status, committed_micro FROM thought_organize_operations WHERE operation_id = 'old-done'").get();
    assert.deepEqual(done, { status: "completed", committed_micro: 500 }, "历史终态行原样保留");
    const indexes = first.db.prepare("SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'idx_thought_organize_operations_running'").all();
    assert.equal(indexes.length, 1, "索引已补");
    // 旧数据可直接被新句柄接口使用：同 ID 重开
    const reopened = store1.beginOperation({ subjectId: "old-subj", operationId: "old-hanging", estimateMicro: 10, dailyBudgetMicro: 0 });
    assert.equal(reopened.attempts, 2);
    assert.deepEqual(store1.settleOperation({ handle: reopened.handle, status: "completed", actualMicro: 10 }), { ok: true, settledMicro: 10 });
    first.db.close();

    // 3) 第二次启动：幂等，无重复收口
    const second = createDatabase({ dbPath: path });
    const store2 = createThoughtOrganizeBudgetStore(second.db);
    assert.equal(store2.recoverStale(), 0);
    const after = second.db.prepare("SELECT committed_micro, reserved_micro FROM thought_organize_budget WHERE subject_id = 'old-subj' AND day_key = '2026-12-20'").get();
    // 上一步同 ID 重开落在真实「今天」的日账上（10 已计入今天）；旧日账不再变
    assert.deepEqual(after, { committed_micro: 800, reserved_micro: 0 });
    assert.equal(second.db.prepare("SELECT COUNT(*) AS n FROM thought_organize_operations").get().n, 2);
    second.db.close();
  } finally {
    rmSync(dir, { recursive: true, force: true }); // 测试自己创建的临时目录
  }
});

test("旧库升级：查询计划走 running 索引，不全表扫描", () => {
  const h = harness();
  for (let i = 0; i < 500; i += 1) {
    h.store.beginOperation({ ...BEGIN, operationId: `op-${i}`, estimateMicro: 1, dailyBudgetMicro: 0, now: h.now() });
  }
  const plan = h.db.prepare("EXPLAIN QUERY PLAN SELECT operation_id FROM thought_organize_operations WHERE status = 'running' AND updated_at < ? ORDER BY updated_at LIMIT ?").all("2000-01-01 00:00:00", 200);
  assert.ok(plan.some((step) => /idx_thought_organize_operations_running/.test(step.detail)), JSON.stringify(plan));
});
