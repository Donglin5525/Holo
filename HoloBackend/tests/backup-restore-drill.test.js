// AI2 · D2 隔离备份恢复演练测试（2026-12-19 后端优化执行包 D2 第 4 条、验收 D2-03 / D2-04）
//
// 证明「备份能恢复出可用的库」，而不只是「备份文件存在」。全程临时目录、合成数据、
// 测试密钥；不构造供应商、推送或网络连接；不触碰任何真实数据库与真实备份。
import assert from "node:assert/strict";
import { test } from "node:test";
import { randomBytes } from "node:crypto";
import { chmodSync, copyFileSync, mkdirSync, mkdtempSync, readdirSync, rmSync, truncateSync, utimesSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import Database from "better-sqlite3";

import {
  DEFAULT_MAX_BACKUP_AGE_MS,
  backupOnline,
  deploymentBackupGate,
  inspectSqliteFile,
  restoreIsolated,
  restorePreflight,
  runDrill,
} from "../scripts/backup-restore-drill.mjs";

const KEY = randomBytes(32).toString("base64");

async function withWorkDir(run) {
  const workDir = mkdtempSync(join(tmpdir(), "holo-drill-test-"));
  try {
    return await run(workDir);
  } finally {
    rmSync(workDir, { recursive: true, force: true }); // 本测试自己创建的临时目录
  }
}

test("D2-03 完整演练：WAL 有未检查点事务时，在线备份可完整恢复，裸拷主库文件会丢数据", async () => {
  const report = await runDrill({ encryptionKey: KEY });

  // 对照组：直接拷贝正在写入的主库文件，拿不到 WAL 里已提交的迟到行
  assert.equal(report.rawCopy.asExpected, true, JSON.stringify(report.rawCopy));
  assert.deepEqual(
    { tasks: report.rawCopy.taskRows, ledger: report.rawCopy.ledgerRows, cost: report.rawCopy.costRows },
    { tasks: 2, ledger: 1, cost: 1 },
  );

  // 在线备份把 WAL 里的事务一并带走：行数与源库一致
  assert.equal(report.restore.preflight.ok, true);
  const checks = report.restore.checks;
  assert.equal(checks.integrity, "ok");
  assert.equal(checks.countsMatch, true, JSON.stringify(checks));
  assert.deepEqual(checks.taskCounts, { completed: 1, queued: 1, running: 1 });
  assert.deepEqual(checks.ledgerCounts, { committed: 1, reserved: 1 });
  assert.equal(checks.costRows, 2);

  // 测试密文能用测试密钥解开、内容一致；迁移版本与源库一致
  assert.equal(checks.decrypt, "ok");
  assert.equal(checks.decryptMatches, true);
  assert.equal(report.restore.migrationMatches, true);

  // 恢复后可读写，且「重启」（关闭后按启动流程重开）后写入仍在
  assert.equal(checks.writtenSurvivesRestart, true);

  // 用时如实记录（合成小库，仅作流程参考）
  assert.ok(Number.isFinite(report.backup.ms) && Number.isFinite(report.restore.ms));
  assert.equal(report.passed, true);
});

test("D2-03 必须明确失败：截断、文件头损坏、过旧、余量不足、密钥不对", async () => {
  const report = await runDrill({ encryptionKey: KEY });
  assert.deepEqual(report.failures, {
    truncated: true,
    headerCorrupt: true,
    stale: true,
    insufficientSpace: true,
    keyUnavailable: true,
    deployGateBlocks: true,
  });
});

test("体检与前置检查：缺失 / 损坏 / 过旧 / 余量不足分别给出受控原因", async () => withWorkDir(async (workDir) => {
  // 缺失
  const missing = restorePreflight(join(workDir, "nope.db"), { freeBytes: null });
  assert.equal(missing.ok, false);
  assert.deepEqual(missing.reasons, ["missing"]);

  // 健康文件：可打开、完整性 ok、带迁移版本
  const db = new Database(join(workDir, "healthy.db"));
  db.exec("CREATE TABLE t (x); INSERT INTO t VALUES (1); CREATE TABLE schema_version (migration_id INTEGER, checksum TEXT, applied_at TEXT); INSERT INTO schema_version VALUES (7, 'c', 'now');");
  db.close();
  const healthy = inspectSqliteFile(join(workDir, "healthy.db"));
  assert.equal(healthy.integrity, "ok");
  assert.equal(healthy.migrationVersion, 7);
  assert.equal(healthy.stale, false);

  // 完整性没问题但不是本服务的库（没有迁移记录表）：单独判为「无法识别」，不冒充可恢复
  const foreign = new Database(join(workDir, "foreign.db"));
  foreign.exec("CREATE TABLE t (x);");
  foreign.close();
  const unrecognized = restorePreflight(join(workDir, "foreign.db"), { freeBytes: null });
  assert.deepEqual(unrecognized.reasons, ["unrecognized"]);

  // 过旧：修改时间早于 RPO 上限
  const stalePath = join(workDir, "stale.db");
  copyFileSync(join(workDir, "healthy.db"), stalePath);
  const old = new Date(Date.now() - DEFAULT_MAX_BACKUP_AGE_MS - 3_600_000);
  utimesSync(stalePath, old, old);
  const stale = restorePreflight(stalePath, { freeBytes: null });
  assert.equal(stale.ok, false);
  assert.deepEqual(stale.reasons, ["stale"]);

  // 截断：完整性校验不过
  const truncatedPath = join(workDir, "truncated.db");
  copyFileSync(join(workDir, "healthy.db"), truncatedPath);
  truncateSync(truncatedPath, 512);
  const truncated = restorePreflight(truncatedPath, { freeBytes: null });
  assert.equal(truncated.ok, false);
  assert.ok(truncated.reasons.includes("corrupt"), truncated.reasons);

  // 余量不足
  const cramped = restorePreflight(join(workDir, "healthy.db"), { freeBytes: 1 });
  assert.equal(cramped.ok, false);
  assert.deepEqual(cramped.reasons, ["insufficient_space"]);
}));

test("隔离恢复不覆盖既有文件；恢复出的库可立即读写", async () => withWorkDir(async (workDir) => {
  const source = new Database(join(workDir, "src.db"));
  source.exec("CREATE TABLE t (x); INSERT INTO t VALUES (42);");
  const backupPath = join(workDir, "backup.db");
  await backupOnline(source, backupPath);
  source.close();

  const target = join(workDir, "isolated");
  const first = restoreIsolated(backupPath, target, {});
  assert.equal(first.database.db.prepare("SELECT x FROM t").get().x, 42);
  first.database.close();

  // 同一目标目录已有恢复文件：拒绝覆盖（避免抹掉上一次恢复现场）
  assert.throws(() => restoreIsolated(backupPath, target, {}), /RESTORE_TARGET_EXISTS/);
}));

test("D2-04 发版前备份闸门：源库损坏时备份失败并阻止发布；源库健康时放行", async () => withWorkDir(async (workDir) => {
  const schema = "CREATE TABLE t (x); INSERT INTO t VALUES (1);"
    + "CREATE TABLE schema_version (migration_id INTEGER, checksum TEXT, applied_at TEXT); INSERT INTO schema_version VALUES (7, 'c', 'now');";
  const good = new Database(join(workDir, "good.db"));
  good.exec(schema);
  const passed = await deploymentBackupGate(good, join(workDir, "gate-ok.db"));
  assert.equal(passed.ok, true, JSON.stringify(passed));
  good.close();

  mkdirSync(join(workDir, "gate"), { recursive: true });
  const brokenPath = join(workDir, "broken.db");
  copyFileSync(join(workDir, "good.db"), brokenPath);
  truncateSync(brokenPath, 512);
  const broken = new Database(brokenPath);
  const blocked = await deploymentBackupGate(broken, join(workDir, "gate", "gate-bad.db"));
  broken.close();
  assert.equal(blocked.ok, false, JSON.stringify(blocked));
  assert.ok(blocked.reasons.length > 0);
}));

test("只读体检：备份目录不可写时仍可用——复制到临时目录检查，原目录里不新增任何文件", async () => withWorkDir(async (workDir) => {
  const source = new Database(join(workDir, "src.db"));
  source.exec("CREATE TABLE t (x); INSERT INTO t VALUES (7);"
    + "CREATE TABLE schema_version (migration_id INTEGER, checksum TEXT, applied_at TEXT); INSERT INTO schema_version VALUES (9, 'c', 'now');");
  source.pragma("journal_mode = WAL"); // 与生产一致：备份文件会带 WAL 标记
  const backupDir = join(workDir, "backups");
  mkdirSync(backupDir);
  const backupPath = join(backupDir, "holo-backup.db");
  await backupOnline(source, backupPath);
  source.close();

  chmodSync(backupDir, 0o555); // 模拟生产上备份目录对运行用户不可写
  let report;
  try {
    report = inspectSqliteFile(backupPath);
  } finally {
    chmodSync(backupDir, 0o755); // 恢复权限，让 withWorkDir 能清理
  }
  assert.equal(report.openError, null);
  assert.equal(report.integrity, "ok");
  assert.equal(report.migrationVersion, 9);
  assert.equal(report.inspectedVia, "temp-copy");
  assert.deepEqual(readdirSync(backupDir), ["holo-backup.db"], "原备份目录里没有被写入任何辅助文件");
  assert.equal(restorePreflight(backupPath, { freeBytes: null }).ok, true);
}));
