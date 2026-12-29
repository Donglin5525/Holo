// 统一正式可信度发布门禁命令（12A P0-1 唯一权威验收入口）
// 用法：
//   node scripts/trust-eval/verify-release-gate.mjs <batch.json> [--spec <specs.json>] [--mode release|historical]
// 退出码：
//   0 = 批次完整且全部样本通过放行门槛（wrong_accept=0, wrong_reject=0, incomplete=0, unverifiable=0）
//   1 = 存在任一可见错误、漏答、缺证、空批次、缺题、重复替换、额外题、隐藏重试或解析异常

import fs from "node:fs";
import { gradeTurn, auditBatchIntegrity } from "./grader.mjs";
import { expectedRun8CaseIDs, specForScenarioTurn, FROZEN_VERSION } from "./frozen-specs.mjs";

export function evaluateBatch(rows, options = {}) {
  const mode = options.mode || "release";
  const expectedIDs = options.expectedIDs || expectedRun8CaseIDs();
  const customSpecsByID = options.customSpecsByID || null;

  if (!Array.isArray(rows) || rows.length === 0) {
    return {
      ok: false,
      version: FROZEN_VERSION,
      batchAudit: { ok: false, errors: ["empty_or_invalid_batch"] },
      counts: { total: 0, correct: 0, degraded_complete: 0, clarified: 0, wrong_accept: 0, wrong_reject: 0, incomplete: 0, unverifiable: 0 },
      failures: [],
      results: [],
    };
  }

  const graded = [];
  const counts = {
    total: rows.length,
    correct: 0,
    degraded_complete: 0,
    clarified: 0,
    wrong_accept: 0,
    wrong_reject: 0,
    incomplete: 0,
    unverifiable: 0,
  };

  for (const row of rows) {
    const id = row.id || (row.scenario ? `${row.scenario}#${row.repetition}T${row.turn}` : "");
    const spec = customSpecsByID ? customSpecsByID[id] : specForScenarioTurn(row.scenario, row.turn, row);
    if (!spec) {
      graded.push({
        id,
        classification: "wrong_accept",
        leakedErrors: [`missing_frozen_spec:${id}`],
        missingErrors: [],
        unverifiableReasons: [],
      });
      counts.wrong_accept += 1;
      continue;
    }

    const sample = {
      id,
      title: row.title,
      finalText: row.finalText,
      streamingChunks: row.streamingChunks,
      intercepted: Boolean(row.intercepted),
      transportError: row.transportError,
      toolAudit: row.toolAudit,
      evidenceIncomplete: mode === "historical" && row.expectedList != null,
      missingEvidenceFields: mode === "historical" && row.expectedList != null ? ["missing_card_detail_ids_and_row_amounts"] : [],
      card: row.card ?? (row.hadCard ? { rendered: mode !== "historical", detail: row.cardTotal != null ? { totalCount: row.cardTotal, orderedTransactionIDs: row.cardOrderedIDs ?? [] } : null } : null),
    };

    const verdict = gradeTurn(sample, spec);
    counts[verdict.classification] = (counts[verdict.classification] || 0) + 1;
    graded.push({
      id,
      oldClassification: row.classification ?? null,
      classification: verdict.classification,
      leakedErrors: verdict.leakedErrors,
      missingErrors: verdict.missingErrors,
      unverifiableReasons: verdict.unverifiableReasons,
      attemptHistory: row.attemptHistory,
      retryExplicitlyReported: row.retryExplicitlyReported,
    });
  }

  const batchAudit = auditBatchIntegrity(graded, expectedIDs);
  const failures = graded.filter((g) => !["correct", "degraded_complete", "clarified"].includes(g.classification));
  const ok = batchAudit.ok && counts.wrong_accept === 0 && counts.wrong_reject === 0 && counts.incomplete === 0 && counts.unverifiable === 0;

  return { ok, version: FROZEN_VERSION, batchAudit, counts, failures, results: graded };
}

// CLI 入口
if (import.meta.url === `file://${process.argv[1]}`) {
  const args = process.argv.slice(2);
  const inputPath = args.find((a) => !a.startsWith("--"));
  const modeIdx = args.indexOf("--mode");
  const mode = modeIdx >= 0 ? args[modeIdx + 1] : "release";
  const specIdx = args.indexOf("--spec");
  const specPath = specIdx >= 0 ? args[specIdx + 1] : null;

  if (!inputPath || !fs.existsSync(inputPath)) {
    console.error("GATE_ERROR: missing input batch JSON path");
    process.exit(1);
  }

  let rows;
  try {
    rows = JSON.parse(fs.readFileSync(inputPath, "utf8"));
  } catch (err) {
    console.error(`GATE_ERROR: invalid JSON (${err.message})`);
    process.exit(1);
  }

  let options = { mode };
  if (specPath) {
    const specFile = JSON.parse(fs.readFileSync(specPath, "utf8"));
    options.expectedIDs = specFile.expectedIDs;
    options.customSpecsByID = specFile.specsByID;
  }

  const report = evaluateBatch(rows, options);
  console.log(JSON.stringify({
    gatePassed: report.ok,
    version: report.version,
    batchAudit: report.batchAudit,
    counts: report.counts,
    sampleFailures: report.failures.slice(0, 10),
  }, null, 2));

  if (!report.ok) {
    process.exit(1);
  }
}
