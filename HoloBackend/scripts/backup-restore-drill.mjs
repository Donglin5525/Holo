#!/usr/bin/env node
// D2 隔离备份恢复演练（2026-12-19 后端优化执行包 D2 第 4 条）。
//
// 目的：证明「从 SQLite 在线备份恢复出来的库可用」，而不只是证明备份文件存在。
// 全程使用临时目录、合成数据与测试密钥：不构造供应商、推送或任何网络连接，
// 不读取、不修改、不删除任何真实数据库或真实备份。
//
// 用法：
//   node scripts/backup-restore-drill.mjs              跑一遍演练并打印报告（默认清理临时目录，--keep 保留）
//   node scripts/backup-restore-drill.mjs --verify <备份文件>
//     只读体检一份备份：能否打开、完整性、迁移版本、新旧程度。不写、不改、不删除原备份。
//     备份目录不可写时，会把备份以只读方式复制到临时目录检查、查完即删（报告里标注 temp-copy）。
//     对生产备份执行本命令属于「操作生产备份」，需东林授权。
//
// 为什么不能直接拷贝正在写入的主库文件：WAL 模式下已提交的事务先写在 -wal 文件里，
// 未检查点之前主库文件里没有它们。本演练用一份「WAL 里有未检查点事务」的合成库，
// 同时做「在线备份」与「裸拷主库文件」两种副本并对照，把这一点跑成可复查的证据。
import Database from "better-sqlite3";
import { randomBytes } from "node:crypto";
import {
  copyFileSync, existsSync, mkdirSync, mkdtempSync, openSync, writeSync, closeSync,
  truncateSync, utimesSync, rmSync, statSync, statfsSync,
} from "node:fs";
import { dirname, join } from "node:path";
import { tmpdir } from "node:os";
import { fileURLToPath } from "node:url";

import { createDatabase } from "../src/db/database.js";
import { createCloudAnalysisTaskStore } from "../src/agent/cloudAnalysisTaskStore.js";
import { createQuotaActionLedgerStore } from "../src/usage/quotaActionLedgerStore.js";
import { createBackgroundCostGuard } from "../src/usage/backgroundCostGuard.js";
import { loadConfig } from "../src/config.js";

/** 建议目标 RPO 24 小时：超过这个时长的备份视为过旧 */
export const DEFAULT_MAX_BACKUP_AGE_MS = 24 * 3600_000;
/** 恢复所需磁盘余量 = 备份体积 × 该系数（恢复后的 WAL、迁移前备份与日志都要落盘） */
const RESTORE_SPACE_FACTOR = 2;

function latestMigrationVersion(db) {
  return db.prepare("SELECT MAX(migration_id) AS id FROM schema_version").get()?.id ?? null;
}

function countBy(db, sql) {
  return Object.fromEntries(db.prepare(sql).all().map((row) => [row.status, row.n]));
}

function freeDiskBytes(path) {
  try {
    const stats = statfsSync(path);
    return Number(stats.bsize) * Number(stats.bavail);
  } catch {
    return null; // 取不到剩余空间时按「未知」处理，不冒充充足
  }
}

/** 一致性备份：SQLite 在线备份 API（与发版脚本的 sqlite3 .backup 是同一机制），会带走 WAL 中已提交的事务 */
export async function backupOnline(sourceDb, destinationPath) {
  mkdirSync(dirname(destinationPath), { recursive: true });
  await sourceDb.backup(destinationPath);
  return destinationPath;
}

/** 只读体检一份 SQLite 文件：存在性、体积、新旧、完整性、迁移版本。任何一项失败都如实返回，不抛裸异常 */
export function inspectSqliteFile(filePath, { now = Date.now(), maxAgeMs = DEFAULT_MAX_BACKUP_AGE_MS } = {}) {
  const report = {
    path: filePath,
    exists: existsSync(filePath),
    bytes: null,
    ageMs: null,
    stale: null,
    integrity: null,
    migrationVersion: null,
    openError: null,
    inspectedVia: "direct", // direct = 原地只读打开；temp-copy = 目录不可写，复制到临时目录检查
  };
  if (!report.exists) return report;
  const stats = statSync(filePath);
  report.bytes = stats.size;
  report.ageMs = Math.max(now - stats.mtimeMs, 0);
  report.stale = report.ageMs > maxAgeMs;
  let inspection = openAndInspect(filePath);
  // 备份目录对运行用户不可写时，带 WAL 标记的库文件连只读打开都要在旁边建辅助文件，会直接失败
  //（实锤 SQLITE_READONLY_DIRECTORY）。原文件只以读方式打开、复制到临时目录里检查，查完即删；
  // 原备份与它所在的目录不会被写入任何东西。
  if (inspection.openError === "SQLITE_READONLY_DIRECTORY") {
    const tempDir = mkdtempSync(join(tmpdir(), "holo-verify-"));
    try {
      const copyPath = join(tempDir, "backup.db");
      copyFileSync(filePath, copyPath);
      for (const suffix of ["-wal", "-shm"]) {
        if (existsSync(filePath + suffix)) copyFileSync(filePath + suffix, copyPath + suffix);
      }
      inspection = { ...openAndInspect(copyPath), inspectedVia: "temp-copy" };
    } catch (error) {
      inspection = { integrity: null, migrationVersion: null, openError: error?.code ?? error?.name ?? "ERROR", inspectedVia: "temp-copy" };
    } finally {
      rmSync(tempDir, { recursive: true, force: true }); // 只清理本次体检自己建的临时目录
    }
  }
  return { ...report, ...inspection };
}

/** 只读打开并体检一个 SQLite 文件 */
function openAndInspect(path) {
  const inspection = { integrity: null, migrationVersion: null, openError: null, inspectedVia: "direct" };
  let db = null;
  try {
    db = new Database(path, { readonly: true, fileMustExist: true });
    inspection.integrity = db.pragma("integrity_check", { simple: true });
    // 没有迁移记录表 = 不是 Holo 后端的库；完整性不受影响，单列出来
    const hasSchemaTable = db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'schema_version'").get();
    if (hasSchemaTable) inspection.migrationVersion = latestMigrationVersion(db);
  } catch (error) {
    inspection.openError = error?.code ?? error?.name ?? "SQLITE_ERROR";
  } finally {
    if (db) db.close();
  }
  return inspection;
}

/** 恢复前置检查：备份缺失、损坏、不是本服务的库、过旧、磁盘余量不足，任一不满足就拒绝恢复 */
export function restorePreflight(filePath, {
  now = Date.now(),
  maxAgeMs = DEFAULT_MAX_BACKUP_AGE_MS,
  freeBytes = freeDiskBytes(filePath),
} = {}) {
  const inspection = inspectSqliteFile(filePath, { now, maxAgeMs });
  const reasons = [];
  if (!inspection.exists) {
    reasons.push("missing");
  } else {
    if (inspection.openError || inspection.integrity !== "ok") reasons.push("corrupt");
    if (!inspection.openError && inspection.migrationVersion === null) reasons.push("unrecognized");
    if (inspection.stale) reasons.push("stale");
    if (freeBytes !== null && freeBytes < inspection.bytes * RESTORE_SPACE_FACTOR) reasons.push("insufficient_space");
  }
  return { ok: reasons.length === 0, reasons, inspection };
}

/** 发版前备份闸门：备份完成且体检通过才放行；任何一步失败都阻止发布（不退回热拷贝） */
export async function deploymentBackupGate(sourceDb, outputFile, { now = Date.now() } = {}) {
  let backedUp = false;
  try {
    await backupOnline(sourceDb, outputFile);
    backedUp = true;
    const verdict = restorePreflight(outputFile, { now, freeBytes: null });
    return { ok: verdict.ok && !verdict.inspection.stale, reasons: verdict.reasons, inspection: verdict.inspection };
  } catch (error) {
    return { ok: false, reasons: [backedUp ? "inspect_failed" : "backup_failed"], error: error?.code ?? error?.name ?? "ERROR" };
  }
}

/** 隔离恢复：把备份复制到目标目录后以正常启动流程打开（启动完整性校验 + 迁移）。不覆盖既有文件 */
export function restoreIsolated(backupPath, targetDir, { encryptionKey } = {}) {
  const restoredPath = join(targetDir, "restored.db");
  if (existsSync(restoredPath)) throw new Error("RESTORE_TARGET_EXISTS");
  mkdirSync(targetDir, { recursive: true });
  copyFileSync(backupPath, restoredPath);
  const database = createDatabase({ dbPath: restoredPath });
  return { database, path: restoredPath, encryptionKey };
}

/** 恢复后核对：完整性、迁移版本、关键行数、测试密文能否解开；返回逐项结论 */
export function verifyRestored(database, { expected, encryptionKey }) {
  const db = database.db;
  const checks = {
    integrity: db.pragma("integrity_check", { simple: true }),
    migrationVersion: latestMigrationVersion(db),
    taskCounts: countBy(db, "SELECT status, COUNT(*) AS n FROM agent_cloud_analysis_tasks GROUP BY status"),
    ledgerCounts: countBy(db, "SELECT status, COUNT(*) AS n FROM quota_action_ledger GROUP BY status"),
    costRows: db.prepare("SELECT COUNT(*) AS n FROM background_cost_calls").get().n,
    decrypt: "not_checked",
    decryptMatches: false,
  };
  const tasks = createCloudAnalysisTaskStore(db, { encryptionKey });
  try {
    const awaiting = tasks.getDecrypted(expected.awaitingResultTaskId, ["result"]);
    checks.decrypt = "ok";
    checks.decryptMatches = awaiting.result === expected.awaitingResult;
  } catch {
    checks.decrypt = "failed"; // 密钥不对或密文损坏：GCM 校验不过
  }
  // 分组查询返回的键序不固定，按键逐项比较
  checks.countsMatch = sameCounts(checks.taskCounts, expected.taskCounts)
    && sameCounts(checks.ledgerCounts, expected.ledgerCounts)
    && checks.costRows === expected.costRows;
  return checks;
}

function sameCounts(left, right) {
  const keys = new Set([...Object.keys(left ?? {}), ...Object.keys(right ?? {})]);
  return [...keys].every((key) => Number(left?.[key] ?? 0) === Number(right?.[key] ?? 0));
}

/** 造一份「模拟旧库」：WAL 模式，先落一批基础行并检查点，再写入只存在于 WAL、尚未检查点的迟到行 */
function buildSyntheticSource(workDir, { encryptionKey, now }) {
  const source = createDatabase({ dbPath: join(workDir, "source", "holo.db") });
  const db = source.db;
  // 关闭自动检查点：之后的写入都留在 WAL 里
  db.pragma("wal_autocheckpoint = 0");
  const tasks = createCloudAnalysisTaskStore(db, { encryptionKey });
  const ledger = createQuotaActionLedgerStore(db, { now: () => new Date(now()) });
  const guard = createBackgroundCostGuard(db, loadConfig().backgroundCost, now);
  const costRequest = { purpose: "drill_background", messages: [{ role: "user", content: "合成后台调用" }], maxTokens: 256 };

  // —— 基础行（会进入检查点，主库文件里有）——
  const queued = tasks.create({ deviceId: "synthetic-device", question: "合成问题：排队中", taskType: "period_replay", now: now() });
  tasks.attachSnapshot({ id: queued.id, snapshot: JSON.stringify({ periodType: "weekly" }), now: now() });
  const running = tasks.create({ deviceId: "synthetic-device", question: "合成问题：执行中被中断", taskType: "deep_analysis", now: now() });
  tasks.attachSnapshot({ id: running.id, snapshot: JSON.stringify({ datasets: {} }), now: now() });
  tasks.transition(running.id, "running", now());
  const committed = ledger.reserve({ subjectId: "purchase:synthetic", quotaType: "deepAnalysis", actionId: "drill-committed", tier: "free" });
  ledger.commit(committed);
  const settledCost = guard.reserveDirect("synthetic-subject", costRequest);
  guard.settleDirect(settledCost, { prompt_tokens: 100, completion_tokens: 10 });
  db.pragma("wal_checkpoint(TRUNCATE)");

  // —— 迟到行（只存在于 WAL，尚未检查点）——
  const awaitingResult = JSON.stringify({ kind: "period_replay", output: "SYNTH-RESULT-AWAITING-FETCH", engine: "cloud-m2a-replay" });
  const awaiting = tasks.create({ deviceId: "synthetic-device", question: "合成问题：待领取结果", taskType: "period_replay", now: now() });
  tasks.attachSnapshot({ id: awaiting.id, snapshot: JSON.stringify({ periodType: "monthly" }), now: now() });
  tasks.transition(awaiting.id, "running", now());
  tasks.complete({ id: awaiting.id, result: awaitingResult, now: now() });
  ledger.reserve({ subjectId: "purchase:synthetic", quotaType: "memoryInsight", actionId: "drill-reserved", tier: "free" });
  guard.reserveDirect("synthetic-subject", costRequest);

  return {
    source,
    db,
    mainPath: join(workDir, "source", "holo.db"),
    expected: {
      awaitingResultTaskId: awaiting.id,
      awaitingResult,
      taskCounts: { queued: 1, running: 1, completed: 1 },
      ledgerCounts: { committed: 1, reserved: 1 },
      costRows: 2,
    },
    // 裸拷主库文件时缺失的正是迟到行：任务少 1、账本少 1、后台成本少 1
    rawCopyExpectation: { taskRows: 2, ledgerRows: 1, costRows: 1 },
  };
}

/** 跑完整演练，返回报告。全部在 workDir 内进行；结束时清理演练目录（需要保留现场传 keepWorkDir） */
export async function runDrill({
  workDir = mkdtempSync(join(tmpdir(), "holo-restore-drill-")),
  encryptionKey = randomBytes(32).toString("base64"),
  now = Date.now,
  log = () => {},
  keepWorkDir = false,
} = {}) {
  try {
    return await drillBody({ workDir, encryptionKey, now, log });
  } finally {
    // 只清理本次演练自己造的合成库目录
    if (!keepWorkDir) rmSync(workDir, { recursive: true, force: true });
  }
}

async function drillBody({ workDir, encryptionKey, now, log }) {
  const startedAt = Date.now();
  const report = { workDir, backup: {}, rawCopy: {}, restore: {}, failures: {}, passed: false };
  const synthetic = buildSyntheticSource(workDir, { encryptionKey, now });
  const { db, mainPath, expected } = synthetic;
  const sourceVersion = latestMigrationVersion(db);
  const backupPath = join(workDir, "backup", "holo-backup.db");
  let mark = Date.now();

  try {
    // 1) 两种副本对照：在线备份 vs 裸拷主库文件（此时 WAL 里有未检查点的迟到行）
    await backupOnline(db, backupPath);
    report.backup = { ms: Date.now() - mark, bytes: statSync(backupPath).size };
    const rawCopyPath = join(workDir, "rawcopy", "holo-rawcopy.db");
    mkdirSync(join(workDir, "rawcopy"), { recursive: true });
    copyFileSync(mainPath, rawCopyPath);
    report.rawCopy = inspectCounts(rawCopyPath);
    report.rawCopy.asExpected = report.rawCopy.taskRows === synthetic.rawCopyExpectation.taskRows
      && report.rawCopy.ledgerRows === synthetic.rawCopyExpectation.ledgerRows
      && report.rawCopy.costRows === synthetic.rawCopyExpectation.costRows;
  } finally {
    db.close(); // 关闭会触发检查点，所以必须放在两种副本都做完之后
  }

  // 2) 恢复前置检查 + 隔离恢复 + 核对
  report.restore.preflight = restorePreflight(backupPath, { now: now() });
  mark = Date.now();
  const restored = restoreIsolated(backupPath, join(workDir, "restored"), { encryptionKey });
  try {
    const checks = verifyRestored(restored.database, { expected, encryptionKey });
    // 读写与「重启」：写入一行 → 关闭 → 重新按启动流程打开 → 仍在
    const store = createCloudAnalysisTaskStore(restored.database.db, { encryptionKey });
    const written = store.create({ deviceId: "synthetic-device", question: "恢复后新写入", now: now() });
    restored.database.close();
    const reopened = createDatabase({ dbPath: restored.path });
    try {
      checks.writtenSurvivesRestart = reopened.db.prepare("SELECT COUNT(*) AS n FROM agent_cloud_analysis_tasks WHERE id = ?").get(written.id).n === 1;
    } finally {
      reopened.close();
    }
    report.restore = {
      ...report.restore,
      ms: Date.now() - mark,
      checks,
      migrationMatches: checks.migrationVersion === sourceVersion,
    };
  } catch (error) {
    report.restore.error = error?.code ?? error?.name ?? "ERROR";
    try { restored.database.close(); } catch { /* 已关闭 */ }
  }

  // 3) 必须明确失败的场景
  report.failures.truncated = failsClearly(() => withCopy(backupPath, workDir, "truncated.db", (copy) => truncateSync(copy, 4096)));
  report.failures.headerCorrupt = failsClearly(() => withCopy(backupPath, workDir, "header-corrupt.db", (copy) => {
    const fd = openSync(copy, "r+");
    writeSync(fd, Buffer.alloc(16), 0, 16, 0);
    closeSync(fd);
  }));
  report.failures.stale = failsClearly(() => withCopy(backupPath, workDir, "stale.db", (copy) => {
    const old = new Date(now() - DEFAULT_MAX_BACKUP_AGE_MS - 3600_000);
    utimesSync(copy, old, old);
  }));
  report.failures.insufficientSpace = (() => {
    const verdict = restorePreflight(backupPath, { now: now(), freeBytes: 0 });
    return !verdict.ok && verdict.reasons.includes("insufficient_space");
  })();
  report.failures.keyUnavailable = (() => {
    const wrongKey = randomBytes(32).toString("base64");
    const attempt = restoreIsolated(backupPath, join(workDir, "wrong-key"), { encryptionKey: wrongKey });
    try {
      const checks = verifyRestored(attempt.database, { expected, encryptionKey: wrongKey });
      return checks.decrypt === "failed" && checks.decryptMatches === false;
    } finally {
      attempt.database.close();
    }
  })();
  // 4) 模拟备份失败必须阻止发布：拿一份已损坏的源做闸门
  const corruptSource = join(workDir, "corrupt-source.db");
  copyFileSync(backupPath, corruptSource);
  truncateSync(corruptSource, 4096);
  const corruptDb = new Database(corruptSource);
  try {
    const gate = await deploymentBackupGate(corruptDb, join(workDir, "gate", "gate-backup.db"), { now: now() });
    report.failures.deployGateBlocks = gate.ok === false;
  } finally {
    corruptDb.close();
  }

  report.passed = report.rawCopy.asExpected
    && report.restore.preflight.ok
    && report.restore.checks?.integrity === "ok"
    && report.restore.checks?.decryptMatches === true
    && report.restore.checks?.countsMatch === true
    && report.restore.checks?.writtenSurvivesRestart === true
    && report.restore.migrationMatches === true
    && Object.values(report.failures).every(Boolean);
  report.totalMs = Date.now() - startedAt;
  log(JSON.stringify(summarize(report), null, 2));
  return report;
}

function inspectCounts(path) {
  const db = new Database(path, { readonly: true });
  try {
    return {
      taskRows: db.prepare("SELECT COUNT(*) AS n FROM agent_cloud_analysis_tasks").get().n,
      ledgerRows: db.prepare("SELECT COUNT(*) AS n FROM quota_action_ledger").get().n,
      costRows: db.prepare("SELECT COUNT(*) AS n FROM background_cost_calls").get().n,
    };
  } finally {
    db.close();
  }
}

function withCopy(source, workDir, name, mutate) {
  const copy = join(workDir, "failure-copies", name);
  mkdirSync(join(workDir, "failure-copies"), { recursive: true });
  copyFileSync(source, copy);
  mutate(copy);
  return restorePreflight(copy, { freeBytes: null });
}

/** 体检必须给出明确的「拒绝」结论（而不是抛异常或误判为可用） */
function failsClearly(run) {
  try {
    const verdict = run();
    return verdict.ok === false && verdict.reasons.length > 0;
  } catch {
    return false;
  }
}

function summarize(report) {
  const { workDir, ...rest } = report;
  return { ...rest, workDir: "(临时目录，已省略)" };
}

async function main() {
  const [command, target] = process.argv.slice(2);
  if (command === "--verify") {
    if (!target) {
      console.error("用法：--verify <备份文件>");
      process.exit(2);
    }
    console.log(JSON.stringify(inspectSqliteFile(target), null, 2));
    return;
  }
  const keep = process.argv.includes("--keep");
  const report = await runDrill({ log: (text) => console.log(text), keepWorkDir: keep });
  if (keep) console.log(`演练目录已保留：${report.workDir}`);
  console.log(report.passed ? "恢复演练通过" : "恢复演练未通过");
  process.exit(report.passed ? 0 : 1);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main().catch((error) => {
    console.error("恢复演练执行失败：", error?.code ?? error?.name ?? "ERROR");
    process.exit(1);
  });
}
