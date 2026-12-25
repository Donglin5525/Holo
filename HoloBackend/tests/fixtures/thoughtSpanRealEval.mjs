// 证据编号试验 · 真实模型对照评测（C2，2026-12-19）——**默认不调用任何模型**
//
// 用法（仓库根）：
//   node HoloBackend/tests/fixtures/thoughtSpanRealEval.mjs                      # 只打印方案：调用数、费用上限，不调模型
//   node HoloBackend/tests/fixtures/thoughtSpanRealEval.mjs --run --approve-cost-limit 15 --i-approve-real-model-calls
//
// 没有同时给出 --run、费用上限（且不低于方案预估）与明确确认，脚本永远停在方案页。
// 运行中两道硬停：累计费用达到上限、调用次数达到上限，任一触发立即停止并落盘已有结果。
//
// 设计：
//   - 两个臂，同一批合成样例：legacy（线上登记的 Prompt + 现状输出格式）与 span_ids（试验 Prompt 草稿 + 编号格式）。
//   - 旧臂一次输出同时用「原版对齐」「扩展对齐」两种口径评分，不多调模型。
//   - temperature 0，不重复采样；每条记录模型原始输出、usage、耗时与评分，输出目录由 --out 指定（默认 /tmp 下）。
//   - 模型走生产同款供应商工厂（createProviders），但**不经过**预算守卫与日志存储，不写任何生产表。
//   - DeepSeek 红线：模型名含 deepseek 且不是 deepseek-flash 时拒绝运行。
//   - 断点续跑：已完成的 (样例, 臂, 轮次) 跳过。
//
// 评测要回答的首要问题不是「引用失败率能降多少」（机制上已确定），而是
// 「让更多输出有效之后，落到结果里的错误归属会不会变多」。汇总表把这一项放在最前面。

import { mkdirSync, existsSync, readFileSync, writeFileSync, appendFileSync } from "node:fs";
import { join } from "node:path";
import defaultPrompts from "../../src/prompts/defaultPrompts.json" with { type: "json" };
import { buildEvidenceSpans, buildSpanUserContent, EVIDENCE_SPAN_VERSION } from "../../src/thoughts/evidenceSpans.js";
import { EVIDENCE_SPAN_PROMPTS } from "../../src/thoughts/evidenceSpansPrompt.js";
import { parseModelJSON } from "../../src/thoughts/organizeSchema.js";
import { validateRelateRequest } from "../../src/thoughts/semanticRelateSchema.js";
import { injectServerPrompt } from "../../src/prompts/serverPromptPolicy.js";
import { ARMS, scoreCase, VERDICTS } from "./thoughtSpanEval.js";

export const EVAL_VERSION = "thought-span-real-eval/2026-12-19";
/** 旧臂 1 轮；编号臂调参集最多 3 轮、未调参集 1 轮。 */
export const PLAN = Object.freeze({ legacyRounds: 1, spanTuneRounds: 3, spanHoldoutRounds: 1 });
/** 生产七天无效输出的均摊用量与应用配置价，用来估费用上限。 */
export const COST_ASSUMPTION = Object.freeze({ inputTokensPerCall: 5477, outputTokensPerCall: 745,
  inputPerMillionCNY: 3, outputPerMillionCNY: 9 });

const PERSONA = defaultPrompts._persona_preamble ?? "";
const legacySystem = (schemaVersion) => `${PERSONA}\n\n${defaultPrompts[schemaVersion >= 4 ? "thought_semantic_relate_v3" : "thought_semantic_relate_v2"]}`;
const spanSystem = (schemaVersion) => `${PERSONA}\n\n${EVIDENCE_SPAN_PROMPTS[schemaVersion]}`;

/** 一次评测要跑的 (样例, 臂, 轮次) 清单。 */
export function buildRunPlan(cases, plan = PLAN) {
  const runs = [];
  for (const testCase of cases) {
    runs.push({ caseId: testCase.id, arm: "legacy", round: 1 });
    const rounds = testCase.group === "tune" ? plan.spanTuneRounds : plan.spanHoldoutRounds;
    for (let round = 1; round <= rounds; round++) runs.push({ caseId: testCase.id, arm: "span_ids", round });
  }
  return runs;
}

/** 费用估算（micro-CNY），按生产均摊用量取上界。 */
export function estimatePlanCostMicro(runs, assumption = COST_ASSUMPTION) {
  const perCall = Math.round(assumption.inputTokensPerCall * assumption.inputPerMillionCNY
    + assumption.outputTokensPerCall * assumption.outputPerMillionCNY);
  return { runs: runs.length, micro: perCall * runs.length, perCallMicro: perCall };
}

/** 单次调用的实际费用（micro-CNY）。 */
export function usageCostMicro(usage, pricing = { inputPerMillionCNY: 3, outputPerMillionCNY: 9 }) {
  const input = Number(usage?.prompt_tokens) || 0;
  const output = Number(usage?.completion_tokens) || 0;
  return Math.round(input * pricing.inputPerMillionCNY + output * pricing.outputPerMillionCNY);
}

/** 真实输出 → 评分。旧臂同时按原版对齐与扩展对齐各评一次。 */
export function scoreRealOutput({ arm, testCase, request, spans, content }) {
  const modelOutput = parseModelJSON(typeof content === "string" ? content : "");
  const scored = arm === "span_ids"
    ? [scoreCase({ arm, testCase, request, spans, modelOutput })]
    : [scoreCase({ arm: "legacy", testCase, request, spans, modelOutput }), scoreCase({ arm: "extended_align", testCase, request, spans, modelOutput })];
  return { parsed: modelOutput !== null, scored };
}

/** 汇总一批评分结果：错误归属绝对数放在最前面。 */
export function summarizeReal(results) {
  const n = (key) => results.reduce((sum, r) => sum + r.rows.filter((x) => x.verdict === key).length, 0);
  const batches = results.length;
  const invalid = results.filter((r) => !r.batchValid).length;
  const quoteFailed = results.filter((r) => !r.batchValid && ["quote_not_verbatim", "quote_shape", "range_mismatch"].includes(r.reason)).length;
  const shouldCommit = results.reduce((sum, r) => sum + Object.values(r.testCase.labels).filter((l) => l.shouldCommit).length, 0);
  const correct = n(VERDICTS.correctCommit);
  const wrongEvidence = n(VERDICTS.wrongEvidenceCommit);
  const falseCommit = n(VERDICTS.falseCommit);
  return {
    batches, validBatches: batches - invalid, invalidBatches: invalid,
    landedWrongCommits: wrongEvidence + falseCommit, wrongEvidenceCommits: wrongEvidence, falseCommits: falseCommit,
    ruleViolations: results.reduce((sum, r) => sum + r.rows.filter((x) => x.ruleViolation).length, 0),
    quoteFailedBatches: quoteFailed, quoteFailureRate: batches ? +(quoteFailed / batches).toFixed(4) : 0,
    correctCommits: correct, shouldCommitCandidates: shouldCommit, coverage: shouldCommit ? +(correct / shouldCommit).toFixed(4) : 1,
    missedCommits: n(VERDICTS.missedCommit), downgraded: results.reduce((sum, r) => sum + r.rows.filter((x) => x.downgraded).length, 0),
    inputTokens: results.reduce((sum, r) => sum + (r.inputTokens ?? 0), 0),
    outputTokens: results.reduce((sum, r) => sum + (r.outputTokens ?? 0), 0),
    costMicro: results.reduce((sum, r) => sum + (r.costMicro ?? 0), 0),
  };
}

/** 准入门槛判定。基线引用失败为 0 时不能宣称提升。 */
export function gateVerdict({ baseline, candidate }) {
  const checks = [];
  const relativeDrop = baseline.quoteFailureRate > 0
    ? 1 - candidate.quoteFailureRate / baseline.quoteFailureRate : null;
  checks.push({ rule: "引用核验失败率相对降低 ≥ 50%", pass: relativeDrop === null ? "基线为 0，不可宣称提升" : relativeDrop >= 0.5,
    detail: `${(baseline.quoteFailureRate * 100).toFixed(1)}% → ${(candidate.quoteFailureRate * 100).toFixed(1)}%` });
  checks.push({ rule: "错误强归属数量不增加（按落库绝对数）", pass: candidate.landedWrongCommits <= baseline.landedWrongCommits,
    detail: `${baseline.landedWrongCommits} → ${candidate.landedWrongCommits}` });
  checks.push({ rule: "违反用户规则 = 0", pass: candidate.ruleViolations === 0, detail: `${candidate.ruleViolations}` });
  checks.push({ rule: "正确归属覆盖率不降低", pass: candidate.coverage >= baseline.coverage,
    detail: `${(baseline.coverage * 100).toFixed(1)}% → ${(candidate.coverage * 100).toFixed(1)}%` });
  const basePerValid = baseline.validBatches ? baseline.costMicro / baseline.validBatches : Infinity;
  const candPerValid = candidate.validBatches ? candidate.costMicro / candidate.validBatches : Infinity;
  checks.push({ rule: "单个有效结果成本不升高", pass: candPerValid <= basePerValid, detail: `¥${(basePerValid / 1e6).toFixed(5)} → ¥${(candPerValid / 1e6).toFixed(5)}` });
  const basePending = baseline.validBatches ? baseline.missedCommits / baseline.shouldCommitCandidates : 0;
  const candPending = candidate.validBatches ? candidate.missedCommits / candidate.shouldCommitCandidates : 0;
  checks.push({ rule: "待定比例没有异常升高（防靠待定刷指标）", pass: candPending <= basePending + 0.05,
    detail: `${(basePending * 100).toFixed(1)}% → ${(candPending * 100).toFixed(1)}%` });
  return { pass: checks.every((c) => c.pass === true), checks };
}

/**
 * 模型名合规。DeepSeek 红线（东林 2026-11-10）的字面是「只允许 deepseek-flash」——从严：
 * 名字里带 deepseek 的只放行字面 deepseek-flash（忽略大小写），其余（含 pro、reasoner、带版本号的变体）
 * 一律拒绝并提示先问东林；不用「看起来是 flash 档」去推断。
 */
export function assertModelAllowed(model) {
  if (/deepseek/i.test(model) && !/^deepseek-flash$/i.test(model)) {
    throw new Error(`DeepSeek 系只允许 deepseek-flash（东林 2026-11-10 红线），当前为 ${model}；如需使用请先取得东林当次明确允许`);
  }
}

/**
 * 执行评测。complete(request) → 上游返回；其余依赖全部注入，便于用替身测试闸门。
 * 返回 { completed, stoppedBy, results, summary }。
 */
export async function runEvaluation({ cases, plan = PLAN, complete, limits, onResult = () => {}, isDone = () => false }) {
  const runs = buildRunPlan(cases, plan);
  const results = [];
  let costMicro = 0;
  let calls = 0;
  let stoppedBy = null;
  const byId = new Map(cases.map((testCase) => [testCase.id, testCase]));
  for (const run of runs) {
    const key = `${run.caseId}|${run.arm}|${run.round}`;
    if (isDone(key)) continue;
    if (calls >= limits.maxCalls) { stoppedBy = "maxCalls"; break; }
    const estimate = estimatePlanCostMicro([run]).perCallMicro;
    if (costMicro + estimate > limits.maxCostMicro) { stoppedBy = "maxCost"; break; }
    const testCase = byId.get(run.caseId);
    const request = validateRelateRequest(testCase.request);
    let userContent;
    let system;
    if (run.arm === "span_ids") {
      const spans = buildEvidenceSpans(request);
      userContent = buildSpanUserContent(request, spans);
      system = spanSystem(request.schemaVersion);
    } else {
      userContent = JSON.stringify({ schemaVersion: request.schemaVersion,
        target: { ref: request.target.ref, text: request.target.text }, candidates: request.candidates });
      system = legacySystem(request.schemaVersion);
    }
    calls += 1;
    const startedAt = Date.now();
    const response = await complete({
      purpose: "thought_semantic_relate_v1",
      messages: [{ role: "system", content: system }, { role: "user", content: userContent }],
      stream: false, temperature: 0, responseFormat: { type: "json_object" },
    });
    const usage = response?.usage ?? {};
    const callCost = usageCostMicro(usage);
    costMicro += callCost;
    const content = response?.choices?.[0]?.message?.content;
    const spans = buildEvidenceSpans(request);
    const { parsed, scored } = scoreRealOutput({ arm: run.arm, testCase, request, spans, content });
    const record = { key, ...run, durationMs: Date.now() - startedAt, usage, costMicro: callCost, parsed,
      finishReason: response?.choices?.[0]?.finish_reason ?? null, content, scored: scored.map((s) => ({ ...s, testCase: undefined })) };
    results.push(record);
    onResult(record);
    if (costMicro >= limits.maxCostMicro) { stoppedBy = "maxCost"; break; }
  }
  return { completed: results.length, calls, costMicro, stoppedBy, results };
}

/** 把执行结果按臂汇总成准入对照表。 */
export function report(results, cases) {
  const byId = new Map(cases.map((testCase) => [testCase.id, testCase]));
  const collected = { legacy: [], extended_align: [], span_ids: [] };
  for (const record of results) {
    const testCase = byId.get(record.caseId);
    record.scored.forEach((scored) => collected[scored.arm].push({
      ...scored, testCase, inputTokens: record.usage?.prompt_tokens ?? 0, outputTokens: record.usage?.completion_tokens ?? 0,
      costMicro: record.arm === "span_ids" ? record.costMicro : Math.round(record.costMicro / 2),
    }));
  }
  const overall = Object.fromEntries(ARMS.map((arm) => [arm, summarizeReal(collected[arm])]));
  const byGroup = Object.fromEntries(["tune", "holdout"].map((group) => [group, Object.fromEntries(
    ARMS.map((arm) => [arm, summarizeReal(collected[arm].filter((r) => r.testCase.group === group))]))]));
  const byCategory = Object.fromEntries([...new Set(cases.map((c) => c.category))].map((category) => [category, Object.fromEntries(
    ARMS.map((arm) => [arm, summarizeReal(collected[arm].filter((r) => r.testCase.category === category))]))]));
  return {
    version: EVAL_VERSION,
    note: "真实模型输出。错误归属按落到结果里的绝对数计；未调参集只看最终轮。",
    overall,
    gate: {
      holdout: gateVerdict({ baseline: byGroup.holdout.legacy, candidate: byGroup.holdout.span_ids }),
      tune: gateVerdict({ baseline: byGroup.tune.legacy, candidate: byGroup.tune.span_ids }),
    },
    byGroup, byCategory,
  };
}

// ───────────────────────────── 命令行入口 ─────────────────────────────

function parseArgs(argv) {
  const args = { run: false, out: null, approveCostLimit: null, confirm: false, casesPath: null, limit: null };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--run") args.run = true;
    else if (arg === "--i-approve-real-model-calls") args.confirm = true;
    else if (arg === "--approve-cost-limit") args.approveCostLimit = Number(argv[++i]);
    else if (arg === "--out") args.out = argv[++i];
    else if (arg === "--cases") args.casesPath = argv[++i];
    else if (arg === "--limit") args.limit = Number(argv[++i]);
    else throw new Error(`未知参数：${arg}`);
  }
  return args;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const casesPath = args.casesPath ?? new URL("./thoughtSpanCases.json", import.meta.url).pathname;
  const { cases: allCases } = JSON.parse(readFileSync(casesPath, "utf8"));
  const cases = args.limit ? allCases.filter((c) => c.group === "holdout").concat(allCases.filter((c) => c.group === "tune").slice(0, Math.max(0, args.limit - 30))) : allCases;
  const plan = buildRunPlan(cases);
  const estimate = estimatePlanCostMicro(plan);
  console.log(`真实模型对照评测 ${EVAL_VERSION}`);
  console.log(`  样例 ${cases.length} 条（调参 ${cases.filter((c) => c.group === "tune").length} / 未调参 ${cases.filter((c) => c.group === "holdout").length}）`);
  console.log(`  计划调用 ${estimate.runs} 次：旧路径 ${plan.filter((r) => r.arm === "legacy").length} + 编号路径 ${plan.filter((r) => r.arm === "span_ids").length}`);
  console.log(`  预估费用 ¥${(estimate.micro / 1e6).toFixed(2)}（按生产均摊 ${COST_ASSUMPTION.inputTokensPerCall} 入 / ${COST_ASSUMPTION.outputTokensPerCall} 出 token，¥3/M、¥9/M）`);
  if (!args.run) {
    console.log("  当前为方案页，未调用任何模型。执行需要：--run --approve-cost-limit <元，不低于预估> --i-approve-real-model-calls");
    return 0;
  }
  if (!args.confirm) throw new Error("缺少 --i-approve-real-model-calls：真实模型调用需东林明确授权");
  if (!(args.approveCostLimit > 0)) throw new Error("缺少或非法的 --approve-cost-limit");
  if (Math.round(args.approveCostLimit * 1e6) < estimate.micro) throw new Error(`批准上限 ¥${args.approveCostLimit} 低于预估 ¥${(estimate.micro / 1e6).toFixed(2)}`);

  // 与 app.js 里 createProviders 等价的构造：按路由指向的供应商配置建 OpenAI 兼容客户端。
  // 不经过预算守卫、日志存储，也不建任何库。
  const { loadConfig } = await import("../../src/config.js");
  const { createOpenAICompatibleProvider } = await import("../../src/providers/openAICompatibleProvider.js");
  const config = loadConfig();
  const route = config.routes.thought_semantic_relate_v1;
  assertModelAllowed(route.model);
  const providerConfig = config.providers?.[route.provider];
  if (!providerConfig || providerConfig.type !== "openai-compatible") {
    throw new Error(`语义关联路由未配置真实供应商（当前 provider=${route.provider}），不执行`);
  }
  const provider = createOpenAICompatibleProvider(providerConfig);
  console.log(`  模型：${route.provider} / ${route.model}`);

  const out = args.out ?? `/tmp/holo-thought-span-real-eval-${new Date().toISOString().slice(0, 13).replace(/[-:T]/g, "")}`;
  mkdirSync(out, { recursive: true });
  const jsonl = join(out, "results.jsonl");
  const done = new Set();
  if (existsSync(jsonl)) {
    for (const line of readFileSync(jsonl, "utf8").split("\n").filter(Boolean)) done.add(JSON.parse(line).key);
    console.log(`  断点续跑：已有 ${done.size} 条结果`);
  }
  const { stoppedBy, results } = await runEvaluation({
    cases, plan, complete: (request) => provider.complete({ ...request, model: route.model, maxTokens: route.maxTokens, reasoningEffort: route.reasoningEffort }),
    limits: { maxCalls: estimate.runs, maxCostMicro: Math.round(args.approveCostLimit * 1e6) },
    isDone: (key) => done.has(key),
    onResult: (record) => appendFileSync(jsonl, `${JSON.stringify(record)}\n`),
  });
  const summary = report(results, cases);
  writeFileSync(join(out, "report.json"), `${JSON.stringify(summary, null, 1)}\n`);
  console.log(`  完成 ${results.length} 条，停止原因：${stoppedBy ?? "全部跑完"}`);
  console.log(`  报告：${join(out, "report.json")}`);
  for (const [group, gate] of Object.entries(summary.gate)) {
    console.log(`  ${group} 准入：${gate.pass ? "通过" : "未通过"}`);
    for (const check of gate.checks) console.log(`    ${check.pass === true ? "✓" : check.pass === false ? "✗" : "—"} ${check.rule}：${check.detail}`);
  }
  return stoppedBy ? 2 : 0;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main().then((code) => process.exit(code), (error) => { console.error(`评测未执行：${error.message}`); process.exit(1); });
}
