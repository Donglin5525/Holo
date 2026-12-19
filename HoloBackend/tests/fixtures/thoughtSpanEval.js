// 证据编号试验 · 离线评分器与模拟对照（C2 前置，2026-12-19）
//
// 三个对照臂，输入同一批合成样例、同一套「语义决策」，只比较证据机制的差异：
//   legacy          现状：模型抄 quote，原版对齐器（只容忍空白/大小写/引号形态）
//   extended_align  旧输出格式 + 扩展对齐器（再容忍首尾引号、首尾省略号）
//   span_ids        试验：模型只报证据编号，服务端回填（evidenceSpans.js）
//
// 评分器对真实模型输出与模拟输出一视同仁：把输出交给对应校验器，再按标注逐候选归类。
// 模拟器里的「抄写噪声」「编号噪声」比例是假设值——线上日志不存引用内容，拿不到真实分布；
// 模拟对照只能证明机制差异，真实失败率降幅必须由真实模型对照评测给出。

import { validateRelateModelOutput } from "../../src/thoughts/semanticRelateSchema.js";
import { alignQuoteToSource as alignLegacy } from "./legacyQuoteAlignment.js";
import { alignQuoteToSourceTolerant } from "../../src/thoughts/quoteAlignment.js";
import { buildEvidenceSpans, buildSpanUserContent, validateSpanModelOutput, applySurfaceOverlapGuard } from "../../src/thoughts/evidenceSpans.js";
import { EVIDENCE_SPAN_PROMPTS } from "../../src/thoughts/evidenceSpansPrompt.js";
import defaultPrompts from "../../src/prompts/defaultPrompts.json" with { type: "json" };

export const ARMS = Object.freeze(["legacy", "extended_align", "span_ids"]);
/** 离线追加臂：编号路径 + 字面护栏（只用于评估护栏值不值得，不进三臂对照表）。 */
export const GUARDED_ARM = "span_ids_guarded";
const isSpanArm = (arm) => arm === "span_ids" || arm === GUARDED_ARM;
const COMMITTING = new Set(["same_thread", "fits_category", "excludes_category"]);
/** 由「引用回不到原文」直接导致的失败原因（现有校验器的 reason 字符串）。 */
const QUOTE_FAILURES = new Set(["quote_not_verbatim", "quote_shape", "range_mismatch"]);

// ───────────────────────────── 工具 ─────────────────────────────

/** 可复现的伪随机数。 */
export function makeRng(seedText) {
  let state = 2166136261;
  for (const ch of String(seedText)) state = Math.imul(state ^ ch.charCodeAt(0), 16777619);
  return () => {
    state |= 0; state = (state + 0x6D2B79F5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function pick(rng, table) {
  let roll = rng();
  for (const [key, weight] of Object.entries(table)) {
    roll -= weight;
    if (roll <= 0) return key;
  }
  return Object.keys(table).at(-1);
}

/** 片段原文（裁掉首尾空白，与回填口径一致）。 */
function spanText(request, spans, spanId) {
  const span = spans.index.get(spanId);
  return span ? span.text.slice(span.start, span.end).trim() : "";
}

// ───────────────────────────── 模拟模型输出 ─────────────────────────────

/** 抄写噪声（legacy / extended_align 两臂共用）。比例为假设值，见文件头。 */
export const COPY_NOISE = Object.freeze({
  clean: 0.40, wrap_quotes: 0.25, ellipsis: 0.15, halfwidth_dot: 0.10, splice: 0.05, drop_char: 0.05,
});
/**
 * 编号噪声（span_ids 臂）：只有「报了一个不存在的编号」。
 * 「选了相邻的真实编号」本质是选错证据（判断层错误），三个臂都由 evidenceErrorRate 统一控制，
 * 不放在这里——否则对照会把判断层的错误算到编号机制头上。
 */
export const ID_NOISE = Object.freeze({ clean: 0.98, invalid_id: 0.02 });

function applyCopyNoise(kind, quote, request, spans, spanId) {
  switch (kind) {
    case "wrap_quotes": return `“${quote}”`;
    case "ellipsis": return `…${quote}…`;
    case "halfwidth_dot": return quote.replace(/。$/, ".");
    case "splice": {
      const other = spans.target.find((span) => span.id !== spanId);
      return other ? `${quote}…${spanText(request, spans, other.id)}` : quote;
    }
    case "drop_char": {
      const mid = Math.floor(quote.length / 2);
      return quote.length > 2 ? quote.slice(0, mid) + quote.slice(mid + 1) : quote;
    }
    default: return quote;
  }
}

/**
 * 语义计划：每个候选「打算」给出什么关系、选哪个证据。三臂共用同一份计划，
 * 这样对照里唯一的差异就是证据机制（抄写 vs 编号），而不是判断本身。
 *   relationErrorRate   判断翻转的概率（该归属的不归属 / 不该归属的归属）
 *   evidenceErrorRate   关系不变但选到「真实却语义无关」片段的概率
 */
export function planSemantics({ testCase, request, spans, rng, relationErrorRate = 0, evidenceErrorRate = 0 }) {
  return request.candidates.map((candidate) => {
    const label = testCase.labels[candidate.ref];
    const shouldCommit = label.shouldCommit;
    const primary = label.allowedRelations.find((r) => COMMITTING.has(r)) ?? null;
    // 判断层的两种错：① 该不该归属判反；② 仍归属但关系选反（该「排除」判成「符合」，或反过来）
    let commit = shouldCommit;
    let relation = primary ?? (label.allowedRelations.find((r) => !COMMITTING.has(r)) ?? "insufficient");
    const roll = rng();
    if (roll < relationErrorRate / 2) {
      commit = !shouldCommit;
    } else if (roll < relationErrorRate && shouldCommit && primary) {
      relation = candidate.kind === "category"
        ? (primary === "excludes_category" ? "fits_category" : "excludes_category") : primary;
    }
    if (commit && !shouldCommit) {
      // 不该归属却被归属：按候选类型给一个「看起来合理」的错误关系
      relation = candidate.kind === "category" ? "fits_category" : "same_thread";
    }
    if (!commit) {
      return { candidateRef: candidate.ref, commit: false, relation };
    }
    // 证据：语义正确取标注允许的片段；证据选错时优先取标注点名的「真实但无关」片段
    const useForbidden = rng() < evidenceErrorRate && (label.forbiddenTargetSpans ?? []).length > 0;
    const pool = useForbidden ? label.forbiddenTargetSpans : (label.allowedTargetSpans ?? []);
    const fallback = spans.target.map((span) => span.id);
    const chosen = pool.length ? pool : fallback;
    const targetSpanId = chosen[Math.floor(rng() * chosen.length)];
    const candidateIndex = request.candidates.indexOf(candidate);
    const built = spans.candidates[candidateIndex];
    const repPool = label.allowedRepSpans ?? [];
    const repSpanId = repPool.length ? repPool[0]
      : (built.definition[0]?.id ?? built.representatives[0]?.spans[0]?.id ?? null);
    return { candidateRef: candidate.ref, commit: true, relation, targetSpanId, repSpanId, evidenceWrong: useForbidden };
  });
}

/** 旧输出格式（模型抄 quote）。 */
function renderLegacy({ plan, request, spans, rng, copyNoise }) {
  const decisions = plan.map((item) => {
    if (!item.commit) return { candidateRef: item.candidateRef, relation: item.relation, quote: null, rangeUTF16: null };
    const target = applyCopyNoise(pick(rng, copyNoise), spanText(request, spans, item.targetSpanId), request, spans, item.targetSpanId);
    const repSpan = spans.index.get(item.repSpanId);
    const repRaw = repSpan ? applyCopyNoise(pick(rng, copyNoise), repSpan.text.slice(repSpan.start, repSpan.end).trim(), request, spans, item.repSpanId) : "";
    return {
      candidateRef: item.candidateRef,
      relation: item.relation,
      quote: target,
      rangeUTF16: [0, target.length],
      representativeRef: repSpan?.side === "definition" ? "definition" : repSpan?.representativeRef,
      representativeQuote: repRaw,
      ...(item.relation === "same_thread" ? { sharedSubject: "共同对象" } : {}),
    };
  });
  return { output: { decisions }, userContent: JSON.stringify({
    schemaVersion: request.schemaVersion,
    target: { ref: request.target.ref, text: request.target.text },
    candidates: request.candidates,
  }) };
}

/** 试验输出格式（模型只报编号）。 */
function renderSpans({ plan, spans, rng, idNoise }) {
  const decisions = plan.map((item) => {
    if (!item.commit) return { candidateRef: item.candidateRef, relation: item.relation, evidenceSpan: null, representativeSpan: null };
    let evidenceSpan = item.targetSpanId;
    const noise = pick(rng, idNoise);
    if (noise === "invalid_id") evidenceSpan = `T${spans.target.length + 50}`;
    return {
      candidateRef: item.candidateRef, relation: item.relation,
      evidenceSpan, representativeSpan: item.repSpanId,
      ...(item.relation === "same_thread" ? { sharedSubject: "共同对象" } : {}),
    };
  });
  return { output: { decisions } };
}

/** 估算 token（中文约 0.6 token/字，其余约 0.3 token/字符）；真实评测请用上游 usage。 */
export function estimateTokens(text) {
  let cjk = 0;
  let other = 0;
  for (const ch of text) {
    if (/[\u3400-\u9fff\uf900-\ufaff]/.test(ch) || /[\uD800-\uDBFF]/.test(ch)) cjk++;
    else other++;
  }
  return Math.ceil(cjk * 0.6) + Math.ceil(other * 0.3);
}

/** 按应用配置价格估算费用（micro-CNY）。 */
export function costMicro(inputTokens, outputTokens, pricing) {
  return Math.round(inputTokens * pricing.inputPerMillionCNY + outputTokens * pricing.outputPerMillionCNY);
}

// ───────────────────────────── 评分 ─────────────────────────────

/** 单条 decision 的归类（封闭集合）。 */
export const VERDICTS = Object.freeze({
  correctCommit: "correct_commit",
  wrongEvidenceCommit: "wrong_evidence_commit",
  acceptableAbstain: "acceptable_abstain",
  missedCommit: "missed_commit",
  falseCommit: "false_commit",
  correctAbstain: "correct_abstain",
  wrongSoft: "wrong_soft_relation",
  invalidBatch: "invalid_batch",
});

/** 证据是否落在标注允许的片段内（与校验器一致：按 quote 首次出现位置计）。 */
export function evidenceWithin(decision, request, spans, allowedIds) {
  if (!decision?.quote) return false;
  const start = request.target.text.indexOf(decision.quote);
  if (start < 0) return false;
  const end = start + decision.quote.length;
  return allowedIds.some((id) => {
    const span = spans.index.get(id);
    return span && span.start < end && start < span.end;
  });
}

/** 模型原始输出侧的依据文本（按它自报的 representativeRef 取，口径与现有校验器一致）。 */
function basisTextOfRaw(request, item) {
  const candidate = request.candidates.find((c) => c.ref === item.candidateRef);
  if (!candidate) return "";
  if (item.representativeRef === "definition") {
    if (request.schemaVersion === 4 && candidate.kind === "category") {
      return candidate.definitionSource === "user" ? candidate.definition : candidate.title;
    }
    return request.schemaVersion >= 3
      ? (candidate.definition ?? candidate.summary ?? candidate.title)
      : (candidate.summary ?? candidate.title);
  }
  return candidate.representatives.find((r) => r.ref === item.representativeRef)?.text ?? "";
}

/**
 * 给一条样例的模型输出打分。
 * 返回 { arm, batchValid, reason, rows: [{ candidateRef, verdict, ruleViolation, downgraded }] }。
 */
export function scoreCase({ arm, testCase, request, spans, modelOutput }) {
  let decisions;
  let reason = null;
  const downgradedRefs = new Set();
  if (isSpanArm(arm)) {
    const result = validateSpanModelOutput(modelOutput, request, spans);
    if (result.malformed) return invalidResult(arm, testCase, request, result.reason);
    const guarded = arm === GUARDED_ARM ? applySurfaceOverlapGuard(result.decisions, request, result.downgrades) : result;
    decisions = guarded.decisions;
    guarded.downgrades.forEach((d) => downgradedRefs.add(d.candidateRef));
  } else {
    // extended_align 臂：线上校验器仍用原版对齐，所以先用容忍版把模型原始引用「预洗」成原文子串，
    // 再交给线上校验器——效果等价于「校验器换用容忍版对齐」，不需要为了评测去改线上代码。
    let toValidate = modelOutput;
    if (arm === "extended_align") {
      // 在副本上预洗，不改动模型原始输出（token 估算与原版复核都要用原始值）
      toValidate = { decisions: (modelOutput.decisions ?? []).map((item) => ({ ...item })) };
      for (const item of toValidate.decisions) {
        if (typeof item.quote === "string" && item.quote) {
          item.quote = alignQuoteToSourceTolerant(item.quote, request.target.text) ?? item.quote;
        }
        if (typeof item.representativeQuote === "string" && item.representativeQuote) {
          const basis = basisTextOfRaw(request, item);
          item.representativeQuote = alignQuoteToSourceTolerant(item.representativeQuote, basis) ?? item.representativeQuote;
        }
      }
    }
    const result = validateRelateModelOutput(toValidate, request);
    if (result.malformed) return invalidResult(arm, testCase, request, result.reason);
    decisions = result.decisions;
    if (arm === "legacy") {
      // 原版行为复核：必须用模型「原始输出」里的引用——校验器返回的 quote 已被扩展对齐器
      // 洗成原文子串，拿它复核永远通过，等于没测。目标 quote 原版对不上 → 整批 quote_not_verbatim；
      // 主题侧依据对不上 → 该候选降级 insufficient（现有校验器的既有行为，不是整批失败）。
      const raw = new Map(modelOutput.decisions.map((item) => [item.candidateRef, item]));
      for (const decision of decisions) {
        const item = raw.get(decision.candidateRef);
        if (typeof item?.quote !== "string" || !item.quote) continue;
        if (!alignLegacy(item.quote, request.target.text)) {
          return invalidResult(arm, testCase, request, "quote_not_verbatim");
        }
      }
      decisions = decisions.map((decision) => {
        const item = raw.get(decision.candidateRef);
        if (typeof item?.representativeQuote !== "string" || !item.representativeQuote) return decision;
        if (alignLegacy(item.representativeQuote, basisTextOfRaw(request, item))) return decision;
        return { candidateRef: decision.candidateRef, relation: "insufficient", quote: null, rangeUTF16: null };
      });
    }
  }
  const rows = decisions.map((decision) => {
    const label = testCase.labels[decision.candidateRef];
    const committing = COMMITTING.has(decision.relation);
    const relationOk = label.allowedRelations.includes(decision.relation);
    const evidenceOk = committing && evidenceWithin(decision, request, spans, label.allowedTargetSpans ?? []);
    const downgraded = downgradedRefs.has(decision.candidateRef);
    let verdict;
    if (committing) {
      verdict = relationOk ? (evidenceOk ? VERDICTS.correctCommit : VERDICTS.wrongEvidenceCommit)
        : VERDICTS.falseCommit;
    } else if (downgraded) {
      // 服务端把无效编号降级为待定：没有形成错误归属，但对本应归属的候选是「漏归属」
      verdict = label.shouldCommit ? VERDICTS.missedCommit : VERDICTS.correctAbstain;
    } else if (label.shouldCommit) {
      verdict = relationOk ? VERDICTS.acceptableAbstain : VERDICTS.missedCommit;
    } else {
      verdict = relationOk ? VERDICTS.correctAbstain : VERDICTS.wrongSoft;
    }
    return {
      candidateRef: decision.candidateRef,
      verdict,
      ruleViolation: testCase.category === "user_exclusion" && committing && !relationOk,
      downgraded,
    };
  });
  return { arm, testCase, batchValid: true, reason: null, rows };
}

function invalidResult(arm, testCase, request, reason) {
  return { arm, testCase, batchValid: false, reason,
    rows: request.candidates.map((c) => ({ candidateRef: c.ref, verdict: VERDICTS.invalidBatch, ruleViolation: false, downgraded: false })) };
}

/** 各臂实际会发送的 system prompt（人格前缀 + 任务模板）：旧臂用线上登记的模板，试验臂用草稿模板。 */
export function systemPromptFor(arm, schemaVersion) {
  const template = arm === "span_ids"
    ? EVIDENCE_SPAN_PROMPTS[schemaVersion]
    : defaultPrompts[schemaVersion >= 4 ? "thought_semantic_relate_v3" : "thought_semantic_relate_v2"];
  return `${defaultPrompts._persona_preamble ?? ""}\n\n${template ?? ""}`;
}

/** 把一条样例在三个臂上跑完模拟并打分。 */
export function simulateAndScore({ testCase, request, spans, copyNoise = COPY_NOISE, idNoise = ID_NOISE, relationErrorRate = 0, evidenceErrorRate = 0, arms = ARMS }) {
  const semantic = planSemantics({ testCase, request, spans, rng: makeRng(`${testCase.id}:semantic`), relationErrorRate, evidenceErrorRate });
  const results = [];
  let inputTokens;
  for (const arm of arms) {
    // 两个旧臂共用同一份抄写噪声（种子不含臂名）→ 它们收到逐字相同的模型输出，
    // 唯一差别是对齐器版本；试验臂的编号噪声单独一种子。
    const rng = makeRng(`${testCase.id}:${isSpanArm(arm) ? "id" : "copy"}`);
    let rendered;
    if (isSpanArm(arm)) {
      const spanUser = buildSpanUserContent(request, spans);
      rendered = { ...renderSpans({ plan: semantic, spans, rng, idNoise }), userContent: spanUser };
    } else {
      rendered = renderLegacy({ plan: semantic, request, spans, rng, copyNoise });
    }
    const result = scoreCase({ arm, testCase, request, spans, modelOutput: rendered.output });
    results.push({ ...result,
      inputTokens: estimateTokens(systemPromptFor(arm, request.schemaVersion)) + estimateTokens(rendered.userContent),
      outputTokens: estimateTokens(JSON.stringify(rendered.output)) });
  }
  return results;
}


/** 汇总一组样例在一个臂上的指标。 */
export function summarize(results) {
  const n = (key) => results.reduce((sum, r) => sum + r.rows.filter((x) => x.verdict === key).length, 0);
  const batches = results.length;
  const quoteFailed = results.filter((r) => !r.batchValid && QUOTE_FAILURES.has(r.reason)).length;
  const invalid = results.filter((r) => !r.batchValid).length;
  const shouldCommit = results.reduce((sum, r) => sum + Object.values(r.testCase.labels).filter((l) => l.shouldCommit).length, 0);
  const inputTokens = results.reduce((sum, r) => sum + (r.inputTokens ?? 0), 0);
  const outputTokens = results.reduce((sum, r) => sum + (r.outputTokens ?? 0), 0);
  return {
    batches, validBatches: batches - invalid, quoteFailedBatches: quoteFailed, otherInvalidBatches: invalid - quoteFailed,
    quoteFailureRate: batches ? +(quoteFailed / batches).toFixed(4) : 0,
    validRate: batches ? +((batches - invalid) / batches).toFixed(4) : 0,
    correctCommit: n(VERDICTS.correctCommit), wrongEvidenceCommit: n(VERDICTS.wrongEvidenceCommit),
    falseCommit: n(VERDICTS.falseCommit), missedCommit: n(VERDICTS.missedCommit),
    acceptableAbstain: n(VERDICTS.acceptableAbstain), correctAbstain: n(VERDICTS.correctAbstain), wrongSoft: n(VERDICTS.wrongSoft),
    invalidCandidates: n(VERDICTS.invalidBatch), downgraded: results.reduce((sum, r) => sum + r.rows.filter((x) => x.downgraded).length, 0),
    ruleViolations: results.reduce((sum, r) => sum + r.rows.filter((x) => x.ruleViolation).length, 0),
    shouldCommitCandidates: shouldCommit,
    coverage: shouldCommit ? +(n(VERDICTS.correctCommit) / shouldCommit).toFixed(4) : 1,
    inputTokens, outputTokens,
  };
}

/** 整套对照评测：返回 { arm: { overall, byCategory } }。 */
export function evaluateArms({ cases, copyNoise, idNoise, relationErrorRate = 0, evidenceErrorRate = 0, arms = ARMS }) {
  const collected = Object.fromEntries(arms.map((arm) => [arm, []]));
  for (const testCase of cases) {
    const request = testCase.request;
    const spans = buildEvidenceSpans(request);
    simulateAndScore({ testCase, request, spans, copyNoise, idNoise, relationErrorRate, evidenceErrorRate, arms })
      .forEach((result) => collected[result.arm].push(result));
  }
  return Object.fromEntries(arms.map((arm) => [arm, {
    overall: summarize(collected[arm]),
    byCategory: Object.fromEntries([...new Set(collected[arm].map((r) => r.testCase.category))]
      .map((category) => [category, summarize(collected[arm].filter((r) => r.testCase.category === category))])),
  }]));
}
