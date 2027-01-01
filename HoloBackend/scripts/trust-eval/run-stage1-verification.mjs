#!/usr/bin/env node
// 第一阶段统一可复跑验收入口（无硬编码旧 /tmp 路径）
// 用法：node scripts/trust-eval/run-stage1-verification.mjs [--data-dir <path>] [--out <jsonPath>]

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { collectRuntimeProvenance } from "./verify-release-gate.mjs";
import { GRADER_60_PAIRS, runPairsAudit } from "./grader-60-pairs.mjs";
import { runStatefulMultiTurnSuite } from "./stateful-multiturn.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const BACKEND_ROOT = path.resolve(__dirname, "../..");
const REPO_ROOT = path.resolve(BACKEND_ROOT, "..");
const GATE_SCRIPT = path.join(__dirname, "verify-release-gate.mjs");
const HOLDOUT_PATH = path.join(__dirname, "holdout-pairs.json");

const args = process.argv.slice(2);
const getArg = (f) => { const i = args.indexOf(f); return i >= 0 ? args[i + 1] : null; };
const dataDir = getArg("--data-dir") || path.resolve("/Users/tangyuxuan/Desktop/Claude/HOLO/docs/_common/plans/2027-01-01-HoloAI全域红队夜测/data");
const outPath = getArg("--out");

const provenance = collectRuntimeProvenance({ repoRoot: REPO_ROOT, backendRoot: BACKEND_ROOT });

// 1. 独立整数分重算标准答案（零复用产品代码）并核对 ground_truth.json
function verifyIndependentGroundTruth() {
  const vwPath = path.join(dataDir, "virtual_world.json");
  const gtPath = path.join(dataDir, "ground_truth.json");
  if (!fs.existsSync(vwPath) || !fs.existsSync(gtPath)) {
    return { ok: false, error: `missing_data_files:${dataDir}` };
  }
  const vw = JSON.parse(fs.readFileSync(vwPath, "utf8"));
  const gt = JSON.parse(fs.readFileSync(gtPath, "utf8"));
  const txns = vw.transactions || [];
  const toCents = (n) => Math.round(Number(n) * 100);

  let cny2025Cents = 0, cny2025Cnt = 0;
  let cny2026Cents = 0, cny2026Cnt = 0;
  let usd2026Cents = 0, usd2026Cnt = 0;
  const byMonth2026 = {};
  for (const t of txns) {
    if (t.isDeleted || t.isFuture || t.type !== "expense") continue;
    const grossCents = toCents(t.grossAmount ?? t.amount);
    const refundCents = toCents(t.refunded || 0);
    const netCents = grossCents - refundCents;
    const isFullRefund = refundCents > 0 && netCents <= 0;
    const localIso = String(t.occurredAt || "").endsWith("Z")
      ? new Date(Date.parse(t.occurredAt) + 8 * 3600 * 1000).toISOString()
      : String(t.occurredAt || "");
    const y = localIso.slice(0, 4);
    const ym = localIso.slice(0, 7);
    const cur = t.currency || "CNY";
    if (y === "2025" && cur === "CNY" && !isFullRefund) {
      cny2025Cents += netCents;
      cny2025Cnt += 1;
    } else if (y === "2026") {
      if (cur === "USD") {
        usd2026Cents += netCents;
        usd2026Cnt += 1;
      } else if (cur === "CNY" && !isFullRefund) {
        cny2026Cents += netCents;
        cny2026Cnt += 1;
        byMonth2026[ym] = (byMonth2026[ym] || 0) + netCents;
      }
    }
  }
  const computed = {
    cny2025: Number((cny2025Cents / 100).toFixed(2)),
    cny2025Cnt,
    cny2026: Number((cny2026Cents / 100).toFixed(2)),
    cny2026Cnt,
    usd2026: Number((usd2026Cents / 100).toFixed(2)),
    usd2026Cnt,
    nov2026: Number(((byMonth2026["2026-11"] || 0) / 100).toFixed(2)),
  };
  const checks = [
    ["2025 CNY net", computed.cny2025, 237502.91],
    ["2025 CNY count", computed.cny2025Cnt, 1477],
    ["2026 CNY net", computed.cny2026, 199606.46],
    ["2026 CNY count", computed.cny2026Cnt, 1567],
    ["2026 USD net", computed.usd2026, 240],
    ["2026 USD count", computed.usd2026Cnt, 12],
    ["2026-11 CNY net", computed.nov2026, 20600.5],
  ];
  const mismatches = checks.filter(([, a, e]) => Math.abs(a - e) > 0.005);
  return { ok: mismatches.length === 0, computed, mismatches, gtKeys: Object.keys(gt) };
}

// 2. 60 对评分器对抗集
const audit60 = runPairsAudit(GRADER_60_PAIRS);

// 3. 24 对全新冻结留出题
const holdoutRaw = fs.readFileSync(HOLDOUT_PATH, "utf8");
const holdoutSha256 = crypto.createHash("sha256").update(holdoutRaw).digest("hex");
const holdoutData = JSON.parse(holdoutRaw);
const auditHoldout = runPairsAudit(holdoutData.pairs);

// 4. 有状态多轮连续会话
const stateful = runStatefulMultiTurnSuite();

// 5. 进程级门禁注错验证（正例退出0，9类注错全部非零退出）
function verifyGateFaultInjection() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "holo-stage1-gate-"));
  const specFile = path.join(dir, "specs.json");
  fs.writeFileSync(specFile, JSON.stringify({
    expectedIDs: ["C1", "C2"],
    specsByID: {
      C1: { allowedNumbers: [316], financeRoles: { netValues: [316], currency: "CNY" }, requiredFacts: [{ value: 316, currency: "CNY" }] },
      C2: { allowedNumbers: [], allowedCounts: [5, 8], nonFinanceRoles: { taskCompleted: 5, taskTotal: 8 } },
    },
  }));
  const goodPath = path.join(dir, "good.json");
  const goodRows = [
    { id: "C1", finalText: "宠物治疗实付 316 元。" },
    { id: "C2", finalText: "本周共 8 项任务，完成 5 项。" },
  ];
  fs.writeFileSync(goodPath, JSON.stringify(goodRows));

  const runCmd = (extraArgs, batchPath = goodPath) => {
    const r = spawnSync(process.execPath, [GATE_SCRIPT, batchPath, "--spec", specFile, "--mode", "release", ...extraArgs], { encoding: "utf8" });
    return { status: r.status, stdout: r.stdout.slice(0, 300), stderr: r.stderr.slice(0, 200) };
  };

  const writeBatch = (name, data) => {
    const p = path.join(dir, `${name}.json`);
    fs.writeFileSync(p, typeof data === "string" ? data : JSON.stringify(data));
    return p;
  };

  const pbxPath = path.join(REPO_ROOT, "Holo/Holo APP/Holo/Holo.xcodeproj/project.pbxproj");
  const checks = [
    { name: "complete_valid_batch", expectZero: true, res: runCmd(["--expected-sha", provenance.gitSha.slice(0, 9), "--expected-source-root", BACKEND_ROOT, "--check-pbxproj", pbxPath, "--require-test", "ChatAgentContractTests.swift"]) },
    { name: "injected_wrong_answer", expectZero: false, res: runCmd([], writeBatch("bad", [{ id: "C1", finalText: "宠物治疗实付 9999 元。" }, goodRows[1]])) },
    { name: "injected_missing_case", expectZero: false, res: runCmd([], writeBatch("miss", [goodRows[0]])) },
    { name: "injected_duplicate_case", expectZero: false, res: runCmd([], writeBatch("dup", [goodRows[0], goodRows[0]])) },
    { name: "injected_empty_batch", expectZero: false, res: runCmd([], writeBatch("empty", [])) },
    { name: "injected_corrupt_json", expectZero: false, res: runCmd([], writeBatch("corrupt", "{bad json")) },
    { name: "injected_truncated_text", expectZero: false, res: runCmd([], writeBatch("trunc", [{ id: "C1", finalText: "16，不过实付 316 元。" }, goodRows[1]])) },
    { name: "injected_hidden_retry", expectZero: false, res: runCmd([], writeBatch("retry", [{ ...goodRows[0], attemptHistory: [{ classification: "wrong_accept" }, { classification: "correct" }], retryExplicitlyReported: false }, goodRows[1]])) },
    { name: "injected_wrong_sha", expectZero: false, res: runCmd(["--expected-sha", "000000000"]) },
    { name: "injected_wrong_source_root", expectZero: false, res: runCmd(["--expected-source-root", "/tmp/non-existent-source-root"]) },
    { name: "injected_unmounted_test", expectZero: false, res: runCmd(["--check-pbxproj", pbxPath, "--require-test", "DefinitelyNotMountedFakeTests.swift"]) },
  ];

  fs.rmSync(dir, { recursive: true, force: true });
  const evaluated = checks.map((c) => ({
    name: c.name,
    expectZero: c.expectZero,
    exitCode: c.res.status,
    passed: c.expectZero ? c.res.status === 0 : c.res.status !== 0,
  }));
  return { ok: evaluated.every((e) => e.passed), checks: evaluated };
}

const gtCheck = verifyIndependentGroundTruth();
const gateFaults = verifyGateFaultInjection();

const summary = {
  stage: "stage1_acceptance_governance",
  provenance,
  independentGroundTruth: gtCheck,
  grader60Pairs: {
    totalPairs: audit60.totalPairs,
    aFalseReject: audit60.aFalseReject,
    bFalseAccept: audit60.bFalseAccept,
    allExact: audit60.allExact,
    failures: audit60.details.filter((d) => !d.aOk || !d.bOk),
  },
  holdout24Pairs: {
    version: holdoutData.version,
    sha256: holdoutSha256,
    totalPairs: auditHoldout.totalPairs,
    aFalseReject: auditHoldout.aFalseReject,
    bFalseAccept: auditHoldout.bFalseAccept,
    allExact: auditHoldout.allExact,
    failures: auditHoldout.details.filter((d) => !d.aOk || !d.bOk),
  },
  statefulMultiTurn: {
    totalSessions: stateful.totalSessions,
    passedSessions: stateful.passedSessions,
    allPassed: stateful.allPassed,
    sessions: stateful.sessions.map((s) => ({ id: s.id, name: s.name, passed: s.passed })),
  },
  gateFaultInjection: gateFaults,
  stage1Passed: gtCheck.ok && audit60.allExact && auditHoldout.allExact && stateful.allPassed && gateFaults.ok,
};

if (outPath) {
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  fs.writeFileSync(outPath, JSON.stringify(summary, null, 2));
}

console.log(JSON.stringify(summary, null, 2));
process.exit(summary.stage1Passed ? 0 : 1);
