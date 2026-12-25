#!/usr/bin/env node
/**
 * 清除 AI 调用日志里的历史正文（2026-12-22 P1-03 历史数据处置工具）。
 *
 * 默认只演练（只读，报告会清掉多少行，不动数据）。真正写入必须同时给出
 *   --apply --expect-rows <演练报告的行数>
 * 行数对不上就拒绝执行，防止对着错误的库或过期的报告操作。
 *
 * 只清 request_summary / response_summary 两列；结构化列（用途、耗时、用量、错误码）与
 * 采集标记原样保留，事后仍能审计「这里曾经有过正文」。不清 error_message：
 * 它由错误投影产生，禁令前的旧行可能带上游回显，是否清除属于另一项决定。
 *
 * 用法：
 *   node scripts/purge-captured-log-content.mjs [--db /data/holo-backend.db]
 *   node scripts/purge-captured-log-content.mjs --apply --expect-rows 59
 *
 * 在生产执行属于不可逆操作，必须先获得东林的单独授权。
 */
import Database from "better-sqlite3";

const SELECT = `
  SELECT COUNT(*) AS c FROM ai_call_logs
  WHERE (request_summary IS NOT NULL AND request_summary != '')
     OR (response_summary IS NOT NULL AND response_summary != '')
`;

function parseArgs(argv) {
  const options = { db: process.env.HOLO_DB_PATH ?? "/data/holo-backend.db", apply: false, expectRows: null };
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (arg === "--db") options.db = argv[++index];
    else if (arg === "--apply") options.apply = true;
    else if (arg === "--expect-rows") options.expectRows = Number(argv[++index]);
    else throw new Error(`未知参数: ${arg}`);
  }
  return options;
}

export function purgeCapturedContent({ dbPath, apply = false, expectRows = null }) {
  if (apply && (!Number.isInteger(expectRows) || expectRows < 0)) {
    throw new Error("--apply 必须同时给出 --expect-rows（演练报告里的行数）");
  }
  if (!apply) {
    const db = new Database(dbPath, { readonly: true, fileMustExist: true });
    try {
      return { applied: false, matchedRows: Number(db.prepare(SELECT).get().c) };
    } finally {
      db.close();
    }
  }

  const db = new Database(dbPath, { fileMustExist: true });
  try {
    const run = db.transaction(() => {
      const matched = Number(db.prepare(SELECT).get().c);
      if (matched !== expectRows) {
        throw new Error(`待清除行数 ${matched} 与 --expect-rows ${expectRows} 不一致，拒绝执行`);
      }
      const changes = db.prepare(`
        UPDATE ai_call_logs SET request_summary = NULL, response_summary = NULL
        WHERE (request_summary IS NOT NULL AND request_summary != '')
           OR (response_summary IS NOT NULL AND response_summary != '')
      `).run().changes;
      if (changes !== matched) throw new Error(`实际更新 ${changes} 行与预期 ${matched} 不一致，已回滚`);
      return matched;
    });
    const cleared = run();
    return { applied: true, matchedRows: cleared };
  } finally {
    db.close();
  }
}

function main() {
  const options = parseArgs(process.argv.slice(2));
  const result = purgeCapturedContent({ dbPath: options.db, apply: options.apply, expectRows: options.expectRows });
  if (result.applied) {
    console.log(`已清除 ${result.matchedRows} 行的请求/响应摘要（结构化列与采集标记保留）。`);
  } else {
    console.log(`演练（未改动数据）：${result.matchedRows} 行带非空请求或响应摘要。`);
    if (result.matchedRows > 0) console.log(`确认授权后执行：--apply --expect-rows ${result.matchedRows}`);
  }
}

if (process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href) {
  main();
}
