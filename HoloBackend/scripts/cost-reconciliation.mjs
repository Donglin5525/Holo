#!/usr/bin/env node
/**
 * 成本对账（2026-12-22 P2-10）。只读：把「供应商侧实际发生的成本」与「用户额度」分开算，
 * 并把未知用量单列——未知不等于零成本。
 *
 * 回答的问题：
 *   1. 每类 AI 能力在窗口内真实发起了多少次付费调用、重放命中多少、失败多少；
 *   2. 用量已知的调用花了多少 token；有多少调用量量未知（日志里没有 usage）；
 *   3. 后台成本台账里，预留了多少、实际结算了多少、还有多少挂着没结算，按开发池 / 生产池分开；
 *   4. 每个有效结果（成功且非重放）平均消耗多少 token。
 *
 * 用量未知时本脚本不估算、不按零处理：单独计数并标 unknownCost=true。
 * 用户额度（积分 / 次数）属于计费口径，不在这里折算成钱；两者只并列展示。
 *
 * 用法：
 *   node scripts/cost-reconciliation.mjs [--db /data/holo-backend.db] [--hours 168] [--json]
 *   加 --fail-on-unknown：窗口内存在用量未知的付费调用时以退出码 2 结束。
 */
import Database from "better-sqlite3";

export function reconcileCosts(db, { nowMs = Date.now(), hours = 168 } = {}) {
  const sinceMs = nowMs - hours * 3600 * 1000;
  const sqliteCutoff = new Date(sinceMs).toISOString().slice(0, 19).replace("T", " ");

  // —— 模型调用（供应商成本口径）——
  const calls = db.prepare(`
    SELECT purpose, replay_source, error_message, duration_ms, prompt_tokens, completion_tokens, created_at
    FROM ai_call_logs WHERE created_at >= ?
  `).all(sqliteCutoff);
  const byPurpose = {};
  for (const row of calls) {
    const purpose = row.purpose ?? "unknown";
    const entry = byPurpose[purpose] ??= {
      calls: 0, paidCalls: 0, replay: { cache: 0, inflight: 0, cross_device: 0, other: 0 },
      succeeded: 0, failed: 0, rejectedBeforeUpstream: 0, unknownUsage: 0, unknownCost: false,
      promptTokens: 0, completionTokens: 0, tokensPerSuccess: null,
    };
    entry.calls += 1;
    if (row.replay_source && row.replay_source !== "upstream") {
      entry.replay[row.replay_source in entry.replay ? row.replay_source : "other"] += 1;
      continue; // 重放命中没有新的上游费用
    }
    entry.paidCalls += 1;
    const failed = row.error_message != null;
    // 在上游真正开始之前就被拒的调用（额度不足 / 审核拦截）没有费用：不算失败率，也不算未知
    if (failed && row.duration_ms == null && /quota_exceeded|moderation_blocked/i.test(row.error_message)) {
      entry.rejectedBeforeUpstream += 1;
      continue;
    }
    if (failed) entry.failed += 1; else entry.succeeded += 1;
    const usageKnown = Number.isInteger(row.prompt_tokens) && Number.isInteger(row.completion_tokens);
    if (usageKnown) {
      entry.promptTokens += row.prompt_tokens;
      entry.completionTokens += row.completion_tokens;
    } else {
      entry.unknownUsage += 1;
    }
  }
  for (const entry of Object.values(byPurpose)) {
    if (entry.succeeded > 0) {
      entry.tokensPerSuccess = {
        prompt: Math.round(entry.promptTokens / entry.succeeded),
        completion: Math.round(entry.completionTokens / entry.succeeded),
      };
    }
    entry.unknownCost = entry.unknownUsage > 0;
  }

  // —— 后台成本台账（预算口径：预留与结算）——
  const ledger = db.prepare(`
    SELECT purpose, pool, reserved_micro, charged_micro, created_at FROM background_cost_calls
    WHERE created_at >= ?
  `).all(sinceMs);
  const byPurposeLedger = {};
  for (const row of ledger) {
    const purpose = row.purpose ?? "unknown";
    const pool = row.pool ?? "unknown";
    const entry = byPurposeLedger[purpose] ??= {};
    const bucket = entry[pool] ??= { rows: 0, reservedMicro: 0, settledRows: 0, chargedMicro: 0, unsettledRows: 0, unknownUsageRows: 0 };
    bucket.rows += 1;
    bucket.reservedMicro += Number(row.reserved_micro ?? 0);
    if (row.charged_micro != null) { bucket.settledRows += 1; bucket.chargedMicro += Number(row.charged_micro); }
    else bucket.unsettledRows += 1;
  }
  // 结算金额为空的行里，早已超过任务时限的：用量未知（进程重启 / 结算丢失），不是零成本
  const UNSETTLED_AGE_MS = 60 * 60 * 1000;
  for (const row of ledger) {
    if (row.charged_micro != null || nowMs - Number(row.created_at) < UNSETTLED_AGE_MS) continue;
    byPurposeLedger[row.purpose ?? "unknown"][row.pool ?? "unknown"].unknownUsageRows += 1;
  }
  const ledgerTotals = {};
  for (const pools of Object.values(byPurposeLedger)) {
    for (const [pool, bucket] of Object.entries(pools)) {
      const total = ledgerTotals[pool] ??= { rows: 0, reservedMicro: 0, chargedMicro: 0, unsettledRows: 0, unknownUsageRows: 0 };
      total.rows += bucket.rows;
      total.reservedMicro += bucket.reservedMicro;
      total.chargedMicro += bucket.chargedMicro;
      total.unsettledRows += bucket.unsettledRows;
      total.unknownUsageRows += bucket.unknownUsageRows;
    }
  }

  const unknownUsageCalls = Object.values(byPurpose).reduce((sum, entry) => sum + entry.unknownUsage, 0);
  const unknownLedgerRows = Object.values(ledgerTotals).reduce((sum, entry) => sum + entry.unknownUsageRows, 0);
  return {
    window: { since: new Date(sinceMs).toISOString(), until: new Date(nowMs).toISOString(), hours },
    basis: {
      modelCall: "ai_call_logs 行；重放命中不计付费调用；用量未知的付费调用单列，不按零成本计",
      ledger: "background_cost_calls；charged_micro 为空且超过 1 小时的行视为用量未知",
      quota: "用户额度（积分 / 次数）是计费口径，不折算成成本，不在此表内",
    },
    totals: {
      calls: calls.length,
      paidCalls: Object.values(byPurpose).reduce((sum, entry) => sum + entry.paidCalls, 0),
      replayHits: Object.values(byPurpose).reduce((sum, entry) => sum + Object.values(entry.replay).reduce((a, b) => a + b, 0), 0),
      unknownUsageCalls,
      unknownLedgerRows,
      unknownCost: unknownUsageCalls > 0 || unknownLedgerRows > 0,
    },
    byPurpose,
    ledger: { byPurpose: byPurposeLedger, totals: ledgerTotals },
  };
}

function printSummary(report) {
  const { window, totals, byPurpose, ledger } = report;
  console.log(`成本对账（只读）  窗口 ${window.since} ~ ${window.until}`);
  console.log(`调用 ${totals.calls} 次：付费 ${totals.paidCalls}，重放命中 ${totals.replayHits}，用量未知 ${totals.unknownUsageCalls}${totals.unknownCost ? "（未知不按零成本计）" : ""}`);
  console.log("");
  console.log("用途".padEnd(36), "付费", "成功", "失败", "重放", "用量未知", "每成功一次 token(入/出)");
  for (const [purpose, entry] of Object.entries(byPurpose).sort((a, b) => b[1].paidCalls - a[1].paidCalls)) {
    const per = entry.tokensPerSuccess ? `${entry.tokensPerSuccess.prompt}/${entry.tokensPerSuccess.completion}` : "-";
    console.log(purpose.slice(0, 34).padEnd(36), String(entry.paidCalls).padStart(4), String(entry.succeeded).padStart(4), String(entry.failed).padStart(4),
      String(Object.values(entry.replay).reduce((a, b) => a + b, 0)).padStart(4), String(entry.unknownUsage).padStart(8), per.padStart(18));
  }
  console.log("");
  console.log("后台成本台账（预算口径，单位：计量单位 = 百万分之一元）");
  for (const [pool, entry] of Object.entries(ledger.totals)) {
    console.log(`  ${pool.padEnd(8)} ${entry.rows} 行  预留 ${entry.reservedMicro}  已结算 ${entry.chargedMicro}  未结算 ${entry.unsettledRows} 行  其中用量未知 ${entry.unknownUsageRows} 行`);
  }
  if (Object.keys(ledger.totals).length === 0) console.log("  （窗口内没有记录）");
}

function main() {
  const args = process.argv.slice(2);
  const options = { db: process.env.HOLO_DB_PATH ?? "/data/holo-backend.db", hours: 168, json: false, failOnUnknown: false };
  for (let index = 0; index < args.length; index += 1) {
    if (args[index] === "--db") options.db = args[++index];
    else if (args[index] === "--hours") options.hours = Number(args[++index]);
    else if (args[index] === "--json") options.json = true;
    else if (args[index] === "--fail-on-unknown") options.failOnUnknown = true;
    else throw new Error(`未知参数: ${args[index]}`);
  }
  const db = new Database(options.db, { readonly: true, fileMustExist: true });
  let report;
  try {
    report = reconcileCosts(db, { hours: options.hours });
  } finally {
    db.close();
  }
  if (options.json) console.log(JSON.stringify(report, null, 2)); else printSummary(report);
  if (options.failOnUnknown && report.totals.unknownCost) {
    console.error("窗口内存在用量未知的付费调用或未结算记录，请核查后再下成本结论。");
    process.exitCode = 2;
  }
}

if (process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href) {
  main();
}
