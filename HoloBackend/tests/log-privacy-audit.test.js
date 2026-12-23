import assert from "node:assert/strict";
import { test } from "node:test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, writeFileSync, rmSync, utimesSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { createDatabase } from "../src/db/database.js";
import { createAdminLogStore } from "../src/admin/adminLogStore.js";
import { computeBusinessMetrics } from "../src/observability/businessEvents.js";
import { auditAiCallLogs, auditBackups, auditTextColumns, runAudit } from "../scripts/audit-log-privacy.mjs";
import { purgeCapturedContent } from "../scripts/purge-captured-log-content.mjs";

// 2026-12-22 P1-03：历史日志正文采集范围核查。全部使用合成敏感内容与临时库；
// 工具只数行数与长度，任何输出都不得带出内容。

const SENTINEL_USER = "SYNTH_USER_SECRET_银行卡密码123456";
const SENTINEL_MODEL = "SYNTH_MODEL_SECRET_用户想法原文";
const BAN_SQLITE = "2026-12-18 16:00:00"; // 北京时间 12-19 00:00
const AUDIT_SCRIPT = new URL("../scripts/audit-log-privacy.mjs", import.meta.url).pathname;
const PURGE_SCRIPT = new URL("../scripts/purge-captured-log-content.mjs", import.meta.url).pathname;

function tempDir() {
  return mkdtempSync(join(tmpdir(), "holo-log-privacy-"));
}

function insertCallLog(db, { purpose, createdAt, request = null, response = null, flagged = 0, error = null }) {
  return Number(db.prepare(`
    INSERT INTO ai_call_logs (device_id, call_type, purpose, provider, model, is_stream, request_summary,
      response_summary, redaction_applied, content_capture_enabled, error_message, duration_ms, created_at)
    VALUES (?, 'chat', ?, 'deepseek', 'deepseek-flash', 0, ?, ?, 0, ?, ?, 800, ?)
  `).run("synthetic-device", purpose, request, response, flagged, error, createdAt).lastInsertRowid);
}

function legacyDb() {
  const { db } = createDatabase({ dbPath: ":memory:" });
  // 禁令前：带采集标记且摘要非空（对应线上 59 行的形态）
  insertCallLog(db, { purpose: "chat", createdAt: "2026-12-15 03:00:00", request: JSON.stringify({ messages: [{ role: "user", content: SENTINEL_USER }] }), response: JSON.stringify({ choices: [{ message: { content: SENTINEL_MODEL } }] }), flagged: 1 });
  insertCallLog(db, { purpose: "insight", createdAt: "2026-12-18 11:45:22", request: JSON.stringify({ content: SENTINEL_USER }), response: null, flagged: 1 });
  // 禁令前：无标记、无摘要（线上 1,003 行的形态）
  insertCallLog(db, { purpose: "chat", createdAt: "2026-12-17 02:00:00" });
  return db;
}

test("指标：禁令前存量只提示不报警，禁令后新增立即停止级告警", () => {
  const db = legacyDb();
  const nowMs = Date.parse("2026-12-22T10:00:00.000Z");
  let metrics = computeBusinessMetrics(db, { sinceMs: nowMs - 7 * 24 * 3600 * 1000, nowMs });
  assert.equal(metrics.modelCalls.contentCapture.legacy.rows, 2);
  assert.equal(metrics.modelCalls.contentCapture.legacy.withResponse, 1);
  assert.equal(metrics.modelCalls.contentCapture.sinceBan.rows, 0);
  assert.equal(metrics.alerts.find((alert) => alert.name === "content_capture_new_write"), undefined);
  const legacyAlert = metrics.alerts.find((alert) => alert.name === "content_capture_legacy_present");
  assert.equal(legacyAlert.level, "info");
  assert.equal(legacyAlert.value, 2);

  // 缩短窗口到禁令之后：存量信号不能消失
  metrics = computeBusinessMetrics(db, { sinceMs: nowMs - 2 * 24 * 3600 * 1000, nowMs });
  assert.equal(metrics.modelCalls.contentCapture.legacy.rows, 2);
  assert.ok(metrics.alerts.some((alert) => alert.name === "content_capture_legacy_present"));

  // 禁令后新增一行：无标记但摘要非空（绕过标记的写入路径）
  insertCallLog(db, { purpose: "chat", createdAt: "2026-12-22 09:00:00", request: JSON.stringify({ content: SENTINEL_USER }) });
  metrics = computeBusinessMetrics(db, { sinceMs: nowMs - 2 * 24 * 3600 * 1000, nowMs });
  assert.equal(metrics.modelCalls.contentCapture.sinceBan.rows, 1);
  assert.equal(metrics.modelCalls.contentCapture.sinceBan.withRequest, 1);
  const stop = metrics.alerts.find((alert) => alert.name === "content_capture_new_write");
  assert.equal(stop.level, "stop");
  assert.equal(stop.value, 1);
  assert.equal(JSON.stringify(metrics).includes(SENTINEL_USER), false, "指标输出不得带出摘要内容");
});

test("审计：存量与新增分开统计，按日按用途列数，输出不含任何内容", () => {
  const db = legacyDb();
  insertCallLog(db, { purpose: "weekly_plan_generation", createdAt: "2026-12-21 01:00:00", response: JSON.stringify({ content: SENTINEL_MODEL }), flagged: 1 });
  const report = auditAiCallLogs(db);
  assert.equal(report.totalRows, 4);
  assert.deepEqual(
    { rows: report.legacy.rows, flagged: report.legacy.flagged, withRequest: report.legacy.withRequest, withResponse: report.legacy.withResponse },
    { rows: 2, flagged: 2, withRequest: 2, withResponse: 1 },
  );
  assert.deepEqual(report.legacy.byDay, { "2026-12-15": 1, "2026-12-18": 1 });
  assert.deepEqual(report.legacy.byPurpose, { chat: 1, insight: 1 });
  assert.equal(report.legacy.lastAt, "2026-12-18 11:45:22");
  assert.deepEqual(report.sinceBan.byPurpose, { weekly_plan_generation: 1 });
  assert.equal(JSON.stringify(report).includes("SYNTH_"), false);
});

test("审计：文本列只报长度分布；设计上承载用户文本的表标 by_design，其余长文本标 review", () => {
  const { db } = createDatabase({ dbPath: ":memory:" });
  db.prepare(`INSERT INTO user_feedback (device_id, category, content) VALUES (?, 'other', ?)`)
    .run("d", `x`.repeat(3000) + SENTINEL_USER);
  insertCallLog(db, { purpose: "chat", createdAt: "2026-12-22 01:00:00", request: "y".repeat(2500) });
  const findings = auditTextColumns(db);
  const feedback = findings.find((finding) => finding.table === "user_feedback" && finding.column === "content");
  assert.equal(feedback.review, "by_design");
  assert.equal(feedback.maxChars, 3000 + SENTINEL_USER.length);
  assert.equal(findings.find((finding) => finding.table === "ai_call_logs" && finding.column === "request_summary").review, "review");
  assert.equal(findings.find((finding) => finding.table === "ai_call_logs" && finding.column === "provider").review, "ok");
  assert.equal(JSON.stringify(findings).includes("SYNTH_"), false);
});

test("审计：备份只列文件名、大小与时间，不打开；标出禁令后创建的份数", () => {
  const dir = tempDir();
  try {
    const older = join(dir, "holo-backend-20261210-120000.db");
    const newer = join(dir, "holo-backend-20261220-120000.db");
    writeFileSync(older, "not-a-real-db");
    writeFileSync(newer, "not-a-real-db-either");
    writeFileSync(join(dir, "holo-backend-20261220-120000.db-wal"), "wal");
    writeFileSync(join(dir, "notes.txt"), "x");
    const at = (iso) => { const seconds = Date.parse(iso) / 1000; return seconds; };
    utimesSync(older, at("2026-12-10T04:00:00.000Z"), at("2026-12-10T04:00:00.000Z"));
    utimesSync(newer, at("2026-12-20T04:00:00.000Z"), at("2026-12-20T04:00:00.000Z"));

    const report = auditBackups(dir);
    assert.equal(report.accessible, true);
    assert.equal(report.files, 2, "只数备份文件，不算 WAL 旁文件与说明文件");
    assert.equal(report.createdSinceBan, 1);
    assert.equal(report.oldestModifiedAt, "2026-12-10T04:00:00.000Z");
    assert.equal(report.newestModifiedAt, "2026-12-20T04:00:00.000Z");
    assert.equal(auditBackups(join(dir, "missing")).accessible, false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("审计脚本：以只读方式跑通文件库，--fail-on-new 在有新增时退出码 2，标准输出不含敏感内容", () => {
  const dir = tempDir();
  try {
    const dbPath = join(dir, "audit.db");
    const { db } = createDatabase({ dbPath });
    insertCallLog(db, { purpose: "chat", createdAt: "2026-12-16 03:00:00", request: JSON.stringify({ content: SENTINEL_USER }), flagged: 1 });
    db.close();

    const dry = execFileSync("node", [AUDIT_SCRIPT, "--db", dbPath, "--backups-dir", join(dir, "none"), "--fail-on-new"], { encoding: "utf8" });
    assert.equal(dry.includes("SYNTH_"), false);
    assert.match(dry, /禁令前存量: 1 行/);

    const again = createDatabase({ dbPath });
    insertCallLog(again.db, { purpose: "chat", createdAt: "2026-12-22 02:00:00", response: JSON.stringify({ content: SENTINEL_MODEL }) });
    again.db.close();
    let exitCode = 0;
    try {
      execFileSync("node", [AUDIT_SCRIPT, "--db", dbPath, "--backups-dir", join(dir, "none"), "--fail-on-new"], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
    } catch (error) {
      exitCode = error.status;
      assert.equal(String(error.stdout).includes("SYNTH_"), false);
      assert.equal(String(error.stderr).includes("SYNTH_"), false);
    }
    assert.equal(exitCode, 2);

    // 只读打开：审计前后文件摘要一致
    const json = JSON.parse(execFileSync("node", [AUDIT_SCRIPT, "--db", dbPath, "--backups-dir", join(dir, "none"), "--json"], { encoding: "utf8" }));
    assert.equal(json.aiCallLogs.sinceBan.rows, 1);
    assert.equal(json.mode.startsWith("read-only"), true);
    assert.equal(JSON.stringify(json).includes("SYNTH_"), false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("清除工具：默认只演练；--apply 必须带对的行数，否则拒绝；清除后结构化列与标记保留", () => {
  const dir = tempDir();
  try {
    const dbPath = join(dir, "purge.db");
    const { db } = createDatabase({ dbPath });
    const legacyId = insertCallLog(db, { purpose: "chat", createdAt: "2026-12-16 03:00:00", request: JSON.stringify({ content: SENTINEL_USER }), response: JSON.stringify({ content: SENTINEL_MODEL }), flagged: 1, error: JSON.stringify({ code: "UPSTREAM_ERROR", status: 502 }) });
    insertCallLog(db, { purpose: "chat", createdAt: "2026-12-22 02:00:00" });
    db.close();

    const dry = purgeCapturedContent({ dbPath });
    assert.deepEqual(dry, { applied: false, matchedRows: 1 });

    assert.throws(() => purgeCapturedContent({ dbPath, apply: true }), /--expect-rows/);
    assert.throws(() => purgeCapturedContent({ dbPath, apply: true, expectRows: 2 }), /不一致，拒绝执行/);

    const applied = purgeCapturedContent({ dbPath, apply: true, expectRows: 1 });
    assert.deepEqual(applied, { applied: true, matchedRows: 1 });

    const verify = createDatabase({ dbPath });
    const row = verify.db.prepare("SELECT purpose, request_summary, response_summary, content_capture_enabled, error_message, duration_ms FROM ai_call_logs WHERE id = ?").get(legacyId);
    assert.equal(row.request_summary, null);
    assert.equal(row.response_summary, null);
    assert.equal(row.content_capture_enabled, 1, "采集标记保留，事后仍可审计");
    assert.equal(row.purpose, "chat");
    assert.equal(row.duration_ms, 800);
    assert.equal(row.error_message, JSON.stringify({ code: "UPSTREAM_ERROR", status: 502 }), "错误列不在本工具清除范围");
    verify.db.close();
    assert.equal(purgeCapturedContent({ dbPath }).matchedRows, 0, "重复执行无行可清，幂等");

    const output = execFileSync("node", [PURGE_SCRIPT, "--db", dbPath], { encoding: "utf8" });
    assert.equal(output.includes("SYNTH_"), false);
    assert.match(output, /演练（未改动数据）：0 行/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("写入闸门：合成敏感内容走成功、失败、流式、重放路径，生产运行环境下库里只落元数据", () => {
  for (const runtimeEnvironment of ["production"]) {
    const { db } = createDatabase({ dbPath: ":memory:" });
    // 即使开关被误配为 true，生产运行环境也不得采集
    const store = createAdminLogStore({ db, runtimeEnvironment, contentCaptureEnabled: true });
    const sensitiveRequest = { messages: [{ role: "user", content: SENTINEL_USER }], responseFormat: null };
    for (const [status, result] of [
      ["success", { status: "success", response: { choices: [{ message: { content: SENTINEL_MODEL } }] }, usage: { prompt_tokens: 3, completion_tokens: 4 } }],
      ["error", { status: "error", error: { code: "MODEL_OUTPUT_INVALID", message: `模型输出与原文不符：${SENTINEL_MODEL}`, status: 502 } }],
      ["success", { status: "success", response: { status: "replay_cross_device", content: SENTINEL_MODEL } }],
    ]) {
      const id = store.startAiCall({ deviceId: "d", purpose: "chat", sessionId: null, provider: "p", model: "m", stream: status !== "error", request: sensitiveRequest });
      store.finishAiCall(id, result);
    }
    const raw = JSON.stringify(db.prepare("SELECT request_summary, response_summary, redaction_applied, content_capture_enabled, error_message FROM ai_call_logs").all());
    assert.equal(raw.includes("SYNTH_"), false, "任何路径都不得把合成敏感内容写进库");
    assert.equal(db.prepare("SELECT SUM(content_capture_enabled) AS c FROM ai_call_logs").get().c, 0);
    for (const outlet of [store.list(), store.get("not-exist")]) {
      assert.equal(JSON.stringify(outlet).includes("SYNTH_"), false);
    }
  }
});

test("runAudit 汇总三部分且不带内容；库不存在时明确报错而不是静默通过", () => {
  const dir = tempDir();
  try {
    const dbPath = join(dir, "full.db");
    const { db } = createDatabase({ dbPath });
    insertCallLog(db, { purpose: "chat", createdAt: "2026-12-16 03:00:00", request: SENTINEL_USER, flagged: 1 });
    db.close();
    mkdirSync(join(dir, "offsite"));
    const report = runAudit({ dbPath, backupsDir: join(dir, "offsite") });
    assert.equal(report.aiCallLogs.legacy.rows, 1);
    assert.ok(Array.isArray(report.textColumns));
    assert.equal(JSON.stringify(report).includes("SYNTH_"), false);
    assert.throws(() => runAudit({ dbPath: join(dir, "missing.db"), backupsDir: dir }));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
