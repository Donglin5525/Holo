// 统一正式可信度发布门禁命令（V3：含来源路径、基线 SHA、候选摘要、依赖版本与测试挂载校验）
// 用法：
//   node scripts/trust-eval/verify-release-gate.mjs <batch.json> [--spec <specs.json>] [--mode release|historical]
//     [--expected-sha <sha>] [--expected-source-root <dir>] [--check-pbxproj <pbxprojPath> --require-test <File.swift>]
// 退出码：
//   0 = 版本/路径/挂载全部吻合，批次完整且全部样本通过放行门槛（wrong_accept=0, wrong_reject=0, incomplete=0, unverifiable=0）
//   1 = 任一错误、漏答、缺证、空批次、缺题、重复替换、额外题、隐藏重试、版本错配、路径错配或测试未挂载

import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { gradeTurn, auditBatchIntegrity, GRADER_VERSION } from "./grader.mjs";
import { expectedRun8CaseIDs, specForScenarioTurn, FROZEN_VERSION } from "./frozen-specs.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DEFAULT_BACKEND_ROOT = path.resolve(__dirname, "../..");
const DEFAULT_REPO_ROOT = path.resolve(DEFAULT_BACKEND_ROOT, "..");

export function computeCandidateDigest(backendRoot = DEFAULT_BACKEND_ROOT) {
  const hash = crypto.createHash("sha256");
  const walk = (dir) => {
    if (!fs.existsSync(dir)) return;
    const entries = fs.readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name));
    for (const e of entries) {
      const full = path.join(dir, e.name);
      if (e.isDirectory()) walk(full);
      else if (e.isFile() && /\.(?:m?js|json)$/.test(e.name)) {
        hash.update(path.relative(backendRoot, full));
        hash.update("\0");
        hash.update(fs.readFileSync(full));
        hash.update("\0");
      }
    }
  };
  walk(path.join(backendRoot, "src"));
  walk(path.join(backendRoot, "scripts", "trust-eval"));
  return hash.digest("hex");
}

export function collectRuntimeProvenance(options = {}) {
  const repoRoot = path.resolve(options.repoRoot || DEFAULT_REPO_ROOT);
  const backendRoot = path.resolve(options.backendRoot || DEFAULT_BACKEND_ROOT);
  let gitSha = "unknown";
  try {
    gitSha = execFileSync("git", ["-C", repoRoot, "rev-parse", "HEAD"], { encoding: "utf8" }).trim();
  } catch {
    gitSha = "unavailable";
  }
  return {
    sourceRoot: backendRoot,
    repoRoot,
    gitSha,
    candidateDigest: computeCandidateDigest(backendRoot),
    graderVersion: GRADER_VERSION,
    frozenVersion: FROZEN_VERSION,
    nodeVersion: process.version,
    timezone: Intl.DateTimeFormat().resolvedOptions().timeZone,
    seed: options.seed ?? "20270101",
    timeAnchor: options.timeAnchor ?? "2026-12-31T20:30:00+08:00",
    command: options.command ?? process.argv.join(" "),
  };
}

export function verifyEnvironmentGuards(provenance, options = {}) {
  const errors = [];
  if (options.expectedSha && !provenance.gitSha.startsWith(options.expectedSha)) {
    errors.push(`sha_mismatch:actual=${provenance.gitSha},expected=${options.expectedSha}`);
  }
  if (options.expectedSourceRoot) {
    const exp = fs.existsSync(options.expectedSourceRoot)
      ? fs.realpathSync(options.expectedSourceRoot)
      : path.resolve(options.expectedSourceRoot);
    const act = fs.existsSync(provenance.sourceRoot)
      ? fs.realpathSync(provenance.sourceRoot)
      : path.resolve(provenance.sourceRoot);
    if (act !== exp) {
      errors.push(`source_root_mismatch:actual=${act},expected=${exp}`);
    }
  }
  if (options.checkPbxproj && Array.isArray(options.requiredTests) && options.requiredTests.length > 0) {
    if (!fs.existsSync(options.checkPbxproj)) {
      errors.push(`pbxproj_missing:${options.checkPbxproj}`);
    } else {
      const pbx = fs.readFileSync(options.checkPbxproj, "utf8");
      for (const testFile of options.requiredTests) {
        const escaped = testFile.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
        const hasBuildFile = new RegExp(`(?:^|[\\s/"])${escaped}\\s+in\\s+Sources\\s*\\*\\/`).test(pbx);
        const hasFileRef = new RegExp(`path\\s*=\\s*"?(?:[^"\\s;]*\\/)?${escaped}"?;`).test(pbx);
        if (!hasBuildFile || !hasFileRef) {
          errors.push(`test_not_mounted:${testFile}`);
        }
      }
    }
  }
  return errors;
}

export function evaluateBatch(rows, options = {}) {
  const mode = options.mode || "release";
  const expectedIDs = options.expectedIDs || expectedRun8CaseIDs();
  const customSpecsByID = options.customSpecsByID || null;
  const provenance = collectRuntimeProvenance(options);
  const envErrors = verifyEnvironmentGuards(provenance, options);

  if (!Array.isArray(rows) || rows.length === 0) {
    return {
      ok: false,
      version: FROZEN_VERSION,
      graderVersion: GRADER_VERSION,
      provenance,
      envErrors,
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
      evidenceIncomplete: Boolean(row.evidenceIncomplete) || (mode === "historical" && row.expectedList != null),
      missingEvidenceFields: row.missingEvidenceFields ?? (mode === "historical" && row.expectedList != null ? ["missing_card_detail_ids_and_row_amounts"] : []),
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
  const ok = envErrors.length === 0 && batchAudit.ok && counts.wrong_accept === 0 && counts.wrong_reject === 0 && counts.incomplete === 0 && counts.unverifiable === 0;

  return { ok, version: FROZEN_VERSION, graderVersion: GRADER_VERSION, provenance, envErrors, batchAudit, counts, failures, results: graded };
}

// CLI 入口
if (import.meta.url === `file://${process.argv[1]}`) {
  const args = process.argv.slice(2);
  const getArg = (flag) => {
    const idx = args.indexOf(flag);
    return idx >= 0 ? args[idx + 1] : null;
  };
  const getAllArgs = (flag) => {
    const out = [];
    for (let i = 0; i < args.length; i++) {
      if (args[i] === flag && args[i + 1]) out.push(args[i + 1]);
    }
    return out;
  };
  const inputPath = args.find((a, idx) => !a.startsWith("--") && (idx === 0 || !args[idx - 1].startsWith("--")));
  const mode = getArg("--mode") || "release";
  const specPath = getArg("--spec");
  const expectedSha = getArg("--expected-sha");
  const expectedSourceRoot = getArg("--expected-source-root");
  const checkPbxproj = getArg("--check-pbxproj");
  const requiredTests = getAllArgs("--require-test");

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

  const options = { mode, expectedSha, expectedSourceRoot, checkPbxproj, requiredTests };
  if (specPath) {
    const specFile = JSON.parse(fs.readFileSync(specPath, "utf8"));
    options.expectedIDs = specFile.expectedIDs;
    options.customSpecsByID = specFile.specsByID;
  }

  const report = evaluateBatch(rows, options);
  const exitCode = report.ok ? 0 : 1;
  console.log(JSON.stringify({
    gatePassed: report.ok,
    exitCode,
    version: report.version,
    graderVersion: report.graderVersion,
    provenance: report.provenance,
    envErrors: report.envErrors,
    batchAudit: report.batchAudit,
    counts: report.counts,
    sampleFailures: report.failures.slice(0, 10),
  }, null, 2));

  process.exit(exitCode);
}
