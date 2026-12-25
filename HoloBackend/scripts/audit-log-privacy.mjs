#!/usr/bin/env node
/**
 * 日志隐私只读审计（2026-12-22 P1-03）。
 *
 * 只数行数、列长度和日期，不读取、不输出任何行的内容。用于回答三个问题：
 *   1. AI 调用日志里有多少行带正文采集标记或非空摘要；禁令前的存量、禁令后的新增各多少；
 *   2. 其他表里有没有「不该很长却很长」的文本列（只看长度分布）；
 *   3. 同机备份有哪些、覆盖到哪天（只列文件名、大小、时间，不打开）。
 *
 * 用法：
 *   node scripts/audit-log-privacy.mjs [--db /data/holo-backend.db] [--backups-dir /data/backups] [--json]
 *   加 --fail-on-new：禁令后存在新增违规时以退出码 2 结束（供发版后核验脚本调用）。
 *
 * 以只读方式打开数据库；不做任何写入。
 */
import { readdirSync, statSync } from "node:fs";
import { join } from "node:path";
import Database from "better-sqlite3";

const CONTENT_CAPTURE_BAN_SINCE_MS = Date.parse("2026-12-19T00:00:00+08:00");
const LONG_TEXT_REVIEW_BYTES = 2000;
// 设计上就承载用户自填文本的表（举报、反馈）：列很长是预期，不算异常
const CONTENT_BY_DESIGN_TABLES = new Set(["user_feedback", "content_reports"]);

function parseArgs(argv) {
  const options = { db: process.env.HOLO_DB_PATH ?? "/data/holo-backend.db", backupsDir: "/data/backups", json: false, failOnNew: false };
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (arg === "--db") options.db = argv[++index];
    else if (arg === "--backups-dir") options.backupsDir = argv[++index];
    else if (arg === "--json") options.json = true;
    else if (arg === "--fail-on-new") options.failOnNew = true;
    else throw new Error(`未知参数: ${arg}`);
  }
  return options;
}

function toSqliteUtc(ms) {
  return new Date(Math.floor(ms / 1000) * 1000).toISOString().slice(0, 19).replace("T", " ");
}

export function auditAiCallLogs(db) {
  const banCutoff = toSqliteUtc(CONTENT_CAPTURE_BAN_SINCE_MS);
  const bucket = () => ({ rows: 0, flagged: 0, withRequest: 0, withResponse: 0, withError: 0, byDay: {}, byPurpose: {}, firstAt: null, lastAt: null });
  const result = {
    totalRows: Number(db.prepare("SELECT COUNT(*) AS c FROM ai_call_logs").get().c),
    legacy: bucket(),
    sinceBan: bucket(),
  };
  const rows = db.prepare(`
    SELECT substr(created_at, 1, 10) AS day, created_at, purpose, content_capture_enabled,
           request_summary IS NOT NULL AND request_summary != '' AS has_request,
           response_summary IS NOT NULL AND response_summary != '' AS has_response,
           error_message IS NOT NULL AND error_message != '' AS has_error
    FROM ai_call_logs
    WHERE content_capture_enabled = 1
       OR (request_summary IS NOT NULL AND request_summary != '')
       OR (response_summary IS NOT NULL AND response_summary != '')
  `).all();
  for (const row of rows) {
    const target = row.created_at < banCutoff ? result.legacy : result.sinceBan;
    target.rows += 1;
    if (row.content_capture_enabled === 1) target.flagged += 1;
    if (row.has_request) target.withRequest += 1;
    if (row.has_response) target.withResponse += 1;
    if (row.has_error) target.withError += 1;
    target.byDay[row.day] = (target.byDay[row.day] ?? 0) + 1;
    const purpose = row.purpose ?? "unknown";
    target.byPurpose[purpose] = (target.byPurpose[purpose] ?? 0) + 1;
    if (target.firstAt == null || row.created_at < target.firstAt) target.firstAt = row.created_at;
    if (target.lastAt == null || row.created_at > target.lastAt) target.lastAt = row.created_at;
  }
  return result;
}

/** 每张表每个文本列的非空行数与最大长度。只算长度，不取内容。 */
export function auditTextColumns(db) {
  const tables = db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name").all();
  const findings = [];
  for (const { name } of tables) {
    const columns = db.prepare(`PRAGMA table_info(${quoteIdent(name)})`).all().filter((column) => /^TEXT$/i.test(column.type ?? ""));
    for (const column of columns) {
      const stats = db.prepare(
        `SELECT COUNT(*) AS total, SUM(CASE WHEN ${quoteIdent(column.name)} IS NOT NULL AND ${quoteIdent(column.name)} != '' THEN 1 ELSE 0 END) AS non_empty, MAX(LENGTH(${quoteIdent(column.name)})) AS max_len FROM ${quoteIdent(name)}`,
      ).get();
      if (Number(stats.non_empty ?? 0) === 0) continue;
      const maxLen = Number(stats.max_len ?? 0);
      findings.push({
        table: name,
        column: column.name,
        nonEmptyRows: Number(stats.non_empty),
        maxChars: maxLen,
        review: maxLen >= LONG_TEXT_REVIEW_BYTES ? (CONTENT_BY_DESIGN_TABLES.has(name) ? "by_design" : "review") : "ok",
      });
    }
  }
  return findings;
}

export function auditBackups(backupsDir) {
  let entries;
  try {
    entries = readdirSync(backupsDir);
  } catch {
    return { dir: backupsDir, accessible: false, files: 0 };
  }
  const files = entries
    .filter((name) => /\.(db|sqlite)(\.|$)/i.test(name) && !/-(wal|shm)$/i.test(name))
    .map((name) => {
      const stats = statSync(join(backupsDir, name));
      return { name, bytes: stats.size, modifiedAt: stats.mtime.toISOString() };
    })
    .sort((a, b) => a.modifiedAt.localeCompare(b.modifiedAt));
  return {
    dir: backupsDir,
    accessible: true,
    files: files.length,
    totalBytes: files.reduce((sum, file) => sum + file.bytes, 0),
    oldestModifiedAt: files[0]?.modifiedAt ?? null,
    newestModifiedAt: files.at(-1)?.modifiedAt ?? null,
    // 禁令前仍在采集正文的那段时间（最后标记 2026-12-18）之后创建的备份，都可能带着这些行
    createdSinceBan: files.filter((file) => Date.parse(file.modifiedAt) >= CONTENT_CAPTURE_BAN_SINCE_MS).length,
    sample: files.slice(-5),
  };
}

function quoteIdent(name) {
  return `"${String(name).replaceAll('"', '""')}"`;
}

export function runAudit({ dbPath, backupsDir }) {
  const db = new Database(dbPath, { readonly: true, fileMustExist: true });
  try {
    return {
      generatedAt: new Date().toISOString(),
      mode: "read-only; no row content read or printed",
      dbPath,
      contentCaptureBanSince: new Date(CONTENT_CAPTURE_BAN_SINCE_MS).toISOString(),
      aiCallLogs: auditAiCallLogs(db),
      textColumns: auditTextColumns(db),
      backups: auditBackups(backupsDir),
    };
  } finally {
    db.close();
  }
}

function printSummary(report) {
  const { aiCallLogs, backups } = report;
  console.log(`日志隐私审计（只读，未读取任何行内容）  生成于 ${report.generatedAt}`);
  console.log(`正文采集禁令生效：${report.contentCaptureBanSince}`);
  console.log("");
  console.log(`AI 调用日志共 ${aiCallLogs.totalRows} 行；带采集标记或非空摘要：`);
  for (const label of ["legacy", "sinceBan"]) {
    const bucket = aiCallLogs[label];
    const title = label === "legacy" ? "  禁令前存量" : "  禁令后新增";
    console.log(`${title}: ${bucket.rows} 行（标记 ${bucket.flagged}，请求摘要非空 ${bucket.withRequest}，响应摘要非空 ${bucket.withResponse}，错误文本非空 ${bucket.withError}）`);
    if (bucket.rows > 0) {
      console.log(`    时间 ${bucket.firstAt} ~ ${bucket.lastAt}（UTC）`);
      console.log(`    按日 ${JSON.stringify(bucket.byDay)}`);
      console.log(`    按用途 ${JSON.stringify(bucket.byPurpose)}`);
    }
  }
  console.log("");
  const review = report.textColumns.filter((finding) => finding.review === "review");
  const byDesign = report.textColumns.filter((finding) => finding.review === "by_design");
  console.log(`长文本列（≥${LONG_TEXT_REVIEW_BYTES} 字符，需人工确认用途）：${review.length} 个`);
  for (const finding of review) console.log(`  ${finding.table}.${finding.column}  非空 ${finding.nonEmptyRows} 行  最长 ${finding.maxChars}`);
  console.log(`设计上承载用户文本的列：${byDesign.length} 个（${byDesign.map((finding) => `${finding.table}.${finding.column}`).join(", ") || "无"}）`);
  console.log("");
  if (!backups.accessible) {
    console.log(`备份目录 ${backups.dir} 不可访问（本机可能没有挂载）。`);
  } else {
    console.log(`备份目录 ${backups.dir}：${backups.files} 份，共 ${(backups.totalBytes / 1024 / 1024).toFixed(1)} MiB，最早 ${backups.oldestModifiedAt}，最新 ${backups.newestModifiedAt}`);
    console.log(`  禁令后创建的备份 ${backups.createdSinceBan} 份——存量采集行会随这些备份一起保留，直到备份被清理。`);
  }
}

function main() {
  const options = parseArgs(process.argv.slice(2));
  const report = runAudit({ dbPath: options.db, backupsDir: options.backupsDir });
  if (options.json) {
    console.log(JSON.stringify(report, null, 2));
  } else {
    printSummary(report);
  }
  if (options.failOnNew && report.aiCallLogs.sinceBan.rows > 0) {
    console.error("禁令后存在新增的正文采集行，判定失败。");
    process.exitCode = 2;
  }
}

if (process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href) {
  main();
}
