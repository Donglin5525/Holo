// A · 想法关联可靠性与止损（2026-12-21 后端深度排查与执行包 01-A）
//
// 锁定：
//   1) 线上 86 次「恰好 1400 token」失败不再被折叠成 not_object：按结束原因 / 触顶 / 非法 JSON / 非对象 / 校验器原因分开；
//   2) 输出预算按候选数有界放宽（schema 1 零变化），且紧凑输出在放宽后的上限内放得下；
//   3) 候选 1/3/6/9/12 × schema 1~4 × 类别/脉络/用户规则/排除/长文本/中文标点/Emoji/重复短句/错误引用/截断 的校验矩阵；
//   4) 滚动失败观测：失败-成功-失败…不再被成功清空；主体/池/用途隔离；默认 shadow 不改变行为；
//   5) 分类简报证据失败的细分只用于定位，真实性校验不放松。
// 全部合成数据、桩供应商、内存库，零外网、零真实模型。
import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { validateRelateRequest, validateRelateModelOutput } from "../src/thoughts/semanticRelateSchema.js";
import { parseModelJSON } from "../src/thoughts/organizeSchema.js";
import {
  validateBriefModelOutput, validateBriefRequest, describeBriefEvidenceFailure,
} from "../src/thoughts/categoryBriefSchema.js";
import { classifyRelateFailure, createThoughtSemanticRelateService } from "../src/thoughts/semanticRelateService.js";
import {
  estimateTokens, estimateWorstCaseDecisionTokens, resolveRelateMaxTokens, candidateCountBucket,
} from "../src/thoughts/semanticRelateOutputBudget.js";
import { createBackgroundCostGuard } from "../src/usage/backgroundCostGuard.js";
import { getPrompt } from "../src/prompts/promptRegistry.js";
import { loadConfig } from "../src/config.js";
import { GatewayError } from "../src/errors.js";

const BUDGET = loadConfig().thoughtSemanticRelate.outputBudget;

// ────────────────────────── 夹具 ──────────────────────────

const SENTINEL = "HOLO-A-SENTINEL-9c1d";

/** 造一个 schema N 的合法请求：前 threadCount 个是脉络，其余是类别（最多 9 个） */
function makeRequest(schemaVersion, count, { text } = {}) {
  const threadCount = Math.min(3, count);
  const candidates = Array.from({ length: count }, (_, i) => {
    const isThread = i < threadCount;
    const base = isThread
      ? { ref: `t${i}`, title: `脉络${i}`, kind: "thread", definitionSource: "none",
          representatives: [{ ref: `r${i}a`, text: `第${i}条脉络的代表笔记：跑步配速逐渐稳定。` }] }
      : { ref: `c${i}`, title: `类别${i}`, kind: "category",
          definitionSource: schemaVersion === 4 && i % 2 === 0 ? "user" : "none",
          // schema 4：无用户规则的类别 definition 必须为 null（规则层契约）；schema ≤3 可带类别定义
          ...(schemaVersion === 4
            ? (i % 2 === 0 ? { definition: `收录所有与「类别${i}」相关的内容；纯转载不收。` } : { definition: null })
            : { definition: `类别${i}的定义：个人表达的生活片段。` }),
          representatives: [{ ref: `r${i}b`, text: `类别${i}的纳入例：今天跑步五公里，配速比上月快了十五秒。` }] };
    return base;
  });
  return {
    schemaVersion,
    operationId: "op-a",
    textRevision: "rev-a",
    engineVersion: schemaVersion === 4 ? "thought_semantic_v4.0" : "thought_semantic_v3.0",
    target: { ref: "T0", text: text ?? "今天跑步五公里，配速比上月快了十五秒。！！「真的吗」😊 我觉得很开心。" },
    candidates,
  };
}

const parsedOf = (schemaVersion, count, options) => validateRelateRequest(makeRequest(schemaVersion, count, options));

/** 一条合法决策：类别 → fits_category，脉络 → same_thread */
function decisionFor(candidate, parsed, overrides = {}) {
  const text = parsed.target.text;
  const quote = "今天跑步五公里";
  const start = text.indexOf(quote);
  const rep = candidate.representatives[0];
  const isCategory = candidate.kind === "category";
  const repQuote = rep.text.slice(0, 8);
  return {
    candidateRef: candidate.ref,
    relation: isCategory ? "fits_category" : "same_thread",
    quote,
    rangeUTF16: [start, start + quote.length],
    representativeRef: rep.ref,
    representativeQuote: repQuote,
    ...(!isCategory ? { sharedSubject: "跑步配速" } : {}),
    ...overrides,
  };
}

const validOutput = (parsed, map = (d) => d) => ({ decisions: parsed.candidates.map((c) => map(decisionFor(c, parsed))) });

// ────────────────────────── 1. 失败分类 ──────────────────────────

test("classifyRelateFailure：明确 length 截断 → output_truncated（优先于一切校验原因）", () => {
  assert.equal(classifyRelateFailure({ malformed: true, reason: "not_object" }, { finishReason: "length", outputTokens: 1400, maxTokens: 1400, parsedOutput: null }), "output_truncated");
  assert.equal(classifyRelateFailure({ malformed: true, reason: "decisions_missing" }, { finishReason: "length", outputTokens: 1400, maxTokens: 1400, parsedOutput: {} }), "output_truncated");
});

test("classifyRelateFailure：结束原因未知但输出触顶 → output_at_limit（线上 86 次的形态）", () => {
  assert.equal(classifyRelateFailure({ malformed: true, reason: "not_object" }, { finishReason: "stop", outputTokens: 1400, maxTokens: 1400, parsedOutput: null }), "output_at_limit");
  assert.equal(classifyRelateFailure({ malformed: true, reason: "not_object" }, { finishReason: null, outputTokens: 1400, maxTokens: 1400, parsedOutput: null }), "output_at_limit");
});

test("classifyRelateFailure：未触顶的解析失败 → invalid_json；可解析但非对象 → not_object", () => {
  assert.equal(classifyRelateFailure({ malformed: true, reason: "not_object" }, { finishReason: "stop", outputTokens: 300, maxTokens: 1400, parsedOutput: null }), "invalid_json");
  assert.equal(classifyRelateFailure({ malformed: true, reason: "not_object" }, { finishReason: "stop", outputTokens: 300, maxTokens: 1400, parsedOutput: [1, 2] }), "not_object");
  assert.equal(classifyRelateFailure({ malformed: true, reason: "not_object" }, { finishReason: "stop", outputTokens: 300, maxTokens: 1400, parsedOutput: "x" }), "not_object");
});

test("classifyRelateFailure：校验器的受控原因原样透出，不被折叠", () => {
  for (const reason of ["decisions_missing", "decisions_shape", "candidate_ref_not_allowed", "candidate_ref_duplicated",
    "relation_enum", "relation_cross_kind", "quote_not_verbatim", "range_mismatch", "shared_subject_missing",
    "excludes_category_evidence_incomplete", "confidence_forbidden"]) {
    assert.equal(classifyRelateFailure({ malformed: true, reason }, { finishReason: "stop", outputTokens: 300, maxTokens: 1400, parsedOutput: {} }), reason);
  }
  assert.equal(classifyRelateFailure({ malformed: false, decisions: [] }, { finishReason: "stop", parsedOutput: {} }), null);
});

// ────────────────────────── 2. 校验矩阵：1/3/6/9/12 × schema 1~4 ──────────────────────────

for (const schemaVersion of [1, 2, 3, 4]) {
  for (const count of [1, 3, 6, 9, 12]) {
    test(`矩阵 schema ${schemaVersion} × ${count} 候选：全部合法判断通过，且每个候选恰好一条`, () => {
      if (schemaVersion < 3 && count > 3) return; // 旧协议候选上限 3，由请求校验另行拒绝
      const parsed = parsedOf(schemaVersion, count);
      const result = validateRelateModelOutput(validOutput(parsed), parsed);
      assert.equal(result.malformed, undefined, `不得误拒：${result.reason}`);
      assert.deepEqual(result.decisions.map((d) => d.candidateRef), parsed.candidates.map((c) => c.ref));
    });
  }
}

test("矩阵：旧协议候选超过 3 个仍被请求校验拒绝（放宽只针对 schema ≥3 的候选规模）", () => {
  assert.throws(() => validateRelateRequest(makeRequest(2, 6)));
});

test("紧凑输出：related/none/insufficient 只写 candidateRef+relation（省略 quote/rangeUTF16）同样合法", () => {
  const parsed = parsedOf(3, 6);
  const output = { decisions: parsed.candidates.map((c, i) => (i % 2
    ? { candidateRef: c.ref, relation: "none" }
    : { candidateRef: c.ref, relation: "insufficient" })) };
  const result = validateRelateModelOutput(output, parsed);
  assert.equal(result.malformed, undefined);
  assert.ok(result.decisions.every((d) => d.quote === null && d.rangeUTF16 === null));
});

test("紧凑输出：模型照旧式写法带 quote:null / rangeUTF16:null 仍合法（兼容两种写法）", () => {
  const parsed = parsedOf(3, 3);
  const result = validateRelateModelOutput({ decisions: parsed.candidates.map((c) => ({ candidateRef: c.ref, relation: "none", quote: null, rangeUTF16: null })) }, parsed);
  assert.equal(result.malformed, undefined);
});

test("候选缺失 / 重复 / 外来 ref：部分缺失补 insufficient，空数组/重复/外来 ref 仍整批拒绝", () => {
  const parsed = parsedOf(3, 6);
  const full = validOutput(parsed);
  // 部分缺失（漏 1 个候选）：补齐为 insufficient，不连累已合法的其余 5 个候选
  const partial = validateRelateModelOutput({ decisions: full.decisions.slice(1) }, parsed);
  assert.equal(partial.malformed, undefined);
  assert.equal(partial.decisions.length, 6);
  assert.equal(partial.downgrades.missingDecisions, 1);
  const filledMissing = partial.decisions.find((d) => d.candidateRef === parsed.candidates[0].ref);
  assert.deepEqual(filledMissing, { candidateRef: parsed.candidates[0].ref, relation: "insufficient", quote: null, rangeUTF16: null });
  const dup = [...full.decisions.slice(0, 5), full.decisions[0]];
  assert.equal(validateRelateModelOutput({ decisions: dup }, parsed).reason, "candidate_ref_duplicated");
  const ghost = full.decisions.map((d, i) => (i === 0 ? { ...d, candidateRef: "GHOST" } : d));
  assert.equal(validateRelateModelOutput({ decisions: ghost }, parsed).reason, "candidate_ref_not_allowed");
  // decisions 为空数组但候选非空：仍整批拒绝，不当作「全部无归属」
  assert.equal(validateRelateModelOutput({ decisions: [] }, parsed).reason, "decisions_missing");
});

test("引用不匹配：schema ≥ 2 正向归属目标侧 quote 非原文时单候选降级 insufficient，schema 1 与 excludes_category 仍整批拒绝", () => {
  const parsed = parsedOf(3, 3);
  const full = validOutput(parsed);
  const notVerbatim = full.decisions.map((d, i) => (i === 0 ? { ...d, quote: "这句话原文里没有" } : d));
  const downgraded = validateRelateModelOutput({ decisions: notVerbatim }, parsed);
  assert.equal(downgraded.malformed, undefined);
  assert.equal(downgraded.downgrades.quoteNotVerbatim, 1);
  assert.deepEqual(downgraded.decisions[0], { candidateRef: parsed.candidates[0].ref, relation: "insufficient", quote: null, rangeUTF16: null });
  assert.equal(downgraded.decisions[1].relation, "same_thread", "同批其他合法候选不受影响");
  // schema ≥ 2 的 range 由服务端按首次出现位置重算，模型给的错位 range 不采信也不会误判
  const wrongRange = full.decisions.map((d, i) => (i === 0 ? { ...d, rangeUTF16: [d.rangeUTF16[0] + 1, d.rangeUTF16[1] + 1] } : d));
  assert.equal(validateRelateModelOutput({ decisions: wrongRange }, parsed).malformed, undefined);
  // schema 1 沿用模型给的 range 与严格整批拒绝
  const parsedV1 = parsedOf(1, 2);
  const fullV1 = validOutput(parsedV1);
  assert.equal(validateRelateModelOutput({ decisions: fullV1.decisions.map((d, i) => (i === 0 ? { ...d, quote: "原文没有" } : d)) }, parsedV1).reason, "quote_not_verbatim");
  assert.equal(validateRelateModelOutput({ decisions: fullV1.decisions.map((d, i) => (i === 0 ? { ...d, rangeUTF16: [d.rangeUTF16[0] + 1, d.rangeUTF16[1] + 1] } : d)) }, parsedV1).reason, "range_mismatch");
  // schema 4 excludes_category 目标侧引文不匹配仍整批拒绝
  const parsedV4 = parsedOf(4, 6);
  const userCat = parsedV4.candidates.find((c) => c.definitionSource === "user");
  const badExcl = validOutput(parsedV4, (d) => (d.candidateRef === userCat.ref
    ? { ...d, relation: "excludes_category", quote: "编造目标原文", representativeRef: "definition", representativeQuote: "纯转载不收" }
    : d));
  assert.equal(validateRelateModelOutput(badExcl, parsedV4).reason, "quote_not_verbatim");
});

test("主题侧依据不在候选内：该候选降为依据不足，不写归属、不阻塞其他候选", () => {
  const parsed = parsedOf(3, 3);
  const full = validOutput(parsed);
  const out = full.decisions.map((d, i) => (i === 1 ? { ...d, representativeQuote: "候选里没有的代表笔记文字" } : d));
  const result = validateRelateModelOutput({ decisions: out }, parsed);
  assert.equal(result.malformed, undefined);
  assert.equal(result.decisions[1].relation, "insufficient");
  assert.equal(result.decisions[1].quote, null);
  assert.equal(result.decisions[0].relation, "same_thread");
  assert.equal(result.decisions[2].relation, "same_thread", "其他候选不受影响");
});

test("schema 4：用户规则定义优先，excludes_category 必须逐字引用规则排除句；缺证据整批拒绝", () => {
  const parsed = parsedOf(4, 6);
  const userCategory = parsed.candidates.find((c) => c.definitionSource === "user");
  const full = validOutput(parsed, (d) => (d.candidateRef === userCategory.ref
    ? { ...d, relation: "excludes_category", representativeRef: "definition", representativeQuote: "纯转载不收" }
    : d));
  const result = validateRelateModelOutput(full, parsed);
  assert.equal(result.malformed, undefined);
  const excluded = result.decisions.find((d) => d.candidateRef === userCategory.ref);
  assert.equal(excluded.relation, "excludes_category");
  assert.equal(excluded.representativeQuote, "纯转载不收");
  // 排除句不是规则原文 → 整批拒绝
  const forged = validOutput(parsed, (d) => (d.candidateRef === userCategory.ref
    ? { ...d, relation: "excludes_category", representativeRef: "definition", representativeQuote: "编造的排除句" }
    : d));
  assert.equal(validateRelateModelOutput(forged, parsed).reason, "excludes_category_evidence_incomplete");
  // 非 user 规则的类别不得输出 excludes_category
  const noneCategory = parsed.candidates.find((c) => c.kind === "category" && c.definitionSource === "none");
  const onNone = validOutput(parsed, (d) => (d.candidateRef === noneCategory.ref
    ? { ...d, relation: "excludes_category", representativeRef: "definition", representativeQuote: noneCategory.title }
    : d));
  assert.equal(validateRelateModelOutput(onNone, parsed).reason, "excludes_category_requires_user_rule");
});

test("长文本 + 中文标点 + Emoji + 重复短句：UTF-16 range 与代理对不被切坏", () => {
  const text = "😊 今天跑步五公里，配速比上月快了十五秒！！「真的吗」……今天跑步五公里。🏁 跑步五公里😊";
  const parsed = parsedOf(3, 3, { text });
  const result = validateRelateModelOutput(validOutput(parsed), parsed);
  assert.equal(result.malformed, undefined);
  const d = result.decisions[0];
  assert.equal(text.slice(d.rangeUTF16[0], d.rangeUTF16[1]), d.quote);
  assert.equal(d.rangeUTF16[0], text.indexOf("今天跑步五公里"), "range 指向首次出现位置");
  // Emoji 在引用末尾：不得留下半个代理对
  const emojiParsed = parsedOf(3, 1, { text: "今天跑步五公里😊，配速快了" });
  const target = emojiParsed.candidates[0];
  const emojiOut = { decisions: [{
    candidateRef: target.ref, relation: target.kind === "category" ? "fits_category" : "same_thread",
    quote: "今天跑步五公里😊", representativeRef: target.representatives[0].ref,
    representativeQuote: target.representatives[0].text.slice(0, 8),
    ...(target.kind === "thread" ? { sharedSubject: "跑步" } : {}),
  }] };
  const emojiResult = validateRelateModelOutput(emojiOut, emojiParsed);
  assert.equal(emojiResult.malformed, undefined);
  assert.equal(emojiResult.decisions[0].quote, "今天跑步五公里😊");
  assert.doesNotMatch(emojiResult.decisions[0].quote, /[\uD800-\uDBFF]$/);
});

test("类别与脉络混合：同一笔记可同时 fits_category 与 same_thread（重叠归属允许）", () => {
  const parsed = parsedOf(3, 6);
  const result = validateRelateModelOutput(validOutput(parsed), parsed);
  const relations = result.decisions.map((d) => d.relation);
  assert.ok(relations.includes("fits_category") && relations.includes("same_thread"));
  assert.ok(result.decisions.filter((d) => d.relation === "same_thread").every((d) => typeof d.sharedSubject === "string"));
  assert.ok(result.decisions.filter((d) => d.relation === "fits_category").every((d) => !("sharedSubject" in d)));
});

test("截断输出：删掉末尾括号 → 解析为 null → invalid_json（未触顶）或 output_at_limit（触顶）", () => {
  const parsed = parsedOf(3, 12);
  const full = JSON.stringify(validOutput(parsed));
  const truncated = full.slice(0, -2);
  // 走真实解析路径（parseModelJSON 与服务同源）
  const parsedOutput = parseModelJSON(truncated);
  assert.equal(parsedOutput, null, "残缺 JSON 不得被拼接或部分采信");
  const validated = validateRelateModelOutput(parsedOutput, parsed);
  assert.equal(validated.reason, "not_object");
  assert.equal(classifyRelateFailure(validated, { finishReason: "length", outputTokens: 1400, maxTokens: 1400, parsedOutput }), "output_truncated");
  assert.equal(classifyRelateFailure(validated, { finishReason: "stop", outputTokens: 1400, maxTokens: 1400, parsedOutput }), "output_at_limit");
  assert.equal(classifyRelateFailure(validated, { finishReason: "stop", outputTokens: 900, maxTokens: 1400, parsedOutput }), "invalid_json");
});

// ────────────────────────── 3. 输出预算 ──────────────────────────

test("输出预算：schema 1 零变化；schema ≥2 按候选数有界放宽，不超过硬顶", () => {
  assert.deepEqual(resolveRelateMaxTokens({ routeMaxTokens: 1400, candidateCount: 12, schemaVersion: 1, budget: BUDGET }), { maxTokens: 1400, source: "route" });
  const table = [1, 3, 6, 8, 9, 12].map((n) => [n, resolveRelateMaxTokens({ routeMaxTokens: 1400, candidateCount: n, schemaVersion: 3, budget: BUDGET }).maxTokens]);
  assert.deepEqual(table, [[1, 1400], [3, 1400], [6, 1400], [8, 1400], [9, 1430], [12, 1880]]);
  const capped = resolveRelateMaxTokens({ routeMaxTokens: 1400, candidateCount: 12, schemaVersion: 4, budget: { ...BUDGET, hardCapTokens: 1500 } });
  assert.deepEqual(capped, { maxTokens: 1500, source: "hard_cap" });
  // 路由上限本就更大时不缩小
  assert.equal(resolveRelateMaxTokens({ routeMaxTokens: 4096, candidateCount: 12, schemaVersion: 3, budget: BUDGET }).maxTokens, 4096);
});

test("输出预算：12 候选的「最坏合法紧凑输出」估计 token 数放得进放宽后的上限，放不进旧的 1400", () => {
  for (const schemaVersion of [3, 4]) {
    const perDecision = estimateWorstCaseDecisionTokens({ schemaVersion, quoteChars: 40, representativeQuoteChars: 40 });
    const wrapper = estimateTokens('{"decisions":[]}');
    const worst = wrapper + perDecision * 12;
    const allowed = resolveRelateMaxTokens({ routeMaxTokens: 1400, candidateCount: 12, schemaVersion, budget: BUDGET }).maxTokens;
    assert.ok(worst <= allowed, `schema ${schemaVersion} 最坏紧凑输出 ${worst} 应 ≤ 放宽上限 ${allowed}`);
    assert.ok(worst > 1400, `旧上限 1400 放不下最坏紧凑输出 ${worst}（线上触顶的结构性原因）`);
  }
});

test("候选规模分桶：受控枚举", () => {
  assert.deepEqual([1, 3, 4, 6, 7, 9, 10, 12].map(candidateCountBucket), ["1-3", "1-3", "4-6", "4-6", "7-9", "7-9", "10-12", "10-12"]);
});

// ────────────────────────── 4. 端点：日志分类与上限下传 ──────────────────────────

function stubCompletion(content, { finishReason = "stop", completionTokens = 30 } = {}) {
  return {
    id: "stub", choices: [{ index: 0, message: { role: "assistant", content }, finish_reason: finishReason }],
    usage: { prompt_tokens: 100, completion_tokens: completionTokens, total_tokens: 100 + completionTokens },
  };
}

async function postRelate(app, body) {
  return app.request("/v1/thoughts/semantic-relate", {
    method: "POST", headers: { "content-type": "application/json", "x-holo-device-id": "a-relate-device" },
    body: JSON.stringify(body),
  });
}

test("端点：触顶截断的坏输出 → 502，日志错误码为 output_at_limit，并带候选数与协议版本（无正文）", async () => {
  const seen = [];
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({
    database, auth: { enforceAppAttest: false }, aiCallLogs: { enabled: true },
    thoughtSemanticRelate: { privacyVerified: true }, thoughtScopeRules: { enabled: true },
    routes: { thought_semantic_relate_v1: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 1400 } },
    providerOverrides: new Map([["stub", { async complete(request) { seen.push(request); return stubCompletion('{"decisions":[{"candidateRef":"c0","re', { finishReason: "stop", completionTokens: 1430 }); } }]]),
  });
  const response = await postRelate(app, makeRequest(3, 9));
  assert.equal(response.status, 502);
  assert.equal(seen.length, 1, "不二次调用");
  const row = database.db.prepare("SELECT error_message, candidate_count, schema_version, completion_tokens FROM ai_call_logs ORDER BY id DESC LIMIT 1").get();
  // 输出 token 恰好等于本次上限（9 候选 → 1430）、结束原因为 stop：触顶但原因未知
  assert.equal(JSON.parse(row.error_message).code, "MODEL_OUTPUT_INVALID/output_at_limit");
  assert.equal(row.completion_tokens, 1430, "失败分支不得丢失实际用量");
  // 想法用途不落请求摘要；候选数与协议版本走独立列（迁移 #39），供聚合定位
  assert.equal(row.candidate_count, 9);
  assert.equal(row.schema_version, 3);
  assert.equal(seen[0].maxTokens, 1430, "9 候选时上限按候选数放宽到 1430，并真实下传给供应商");
  assert.ok(!JSON.stringify(row).includes(SENTINEL));
});

test("端点：明确 finish_reason=length → 日志错误码为 output_truncated", async () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({
    database, auth: { enforceAppAttest: false }, aiCallLogs: { enabled: true },
    thoughtSemanticRelate: { privacyVerified: true },
    routes: { thought_semantic_relate_v1: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 1400 } },
    providerOverrides: new Map([["stub", { async complete() { return stubCompletion("不是 JSON", { finishReason: "length", completionTokens: 1400 }); } }]]),
  });
  assert.equal((await postRelate(app, makeRequest(1, 2))).status, 502);
  const row = database.db.prepare("SELECT error_message FROM ai_call_logs ORDER BY id DESC LIMIT 1").get();
  assert.equal(JSON.parse(row.error_message).code, "MODEL_OUTPUT_INVALID/output_truncated");
});

test("服务层：12 候选合法输出 → 上限 1880；≤8 候选上限仍为 1400（成本不因放宽而普遍上升）", async () => {
  // 直接用服务层验证上限下传
  const { createThoughtSemanticRelateService } = await import("../src/thoughts/semanticRelateService.js");
  const config = loadConfig({
    thoughtSemanticRelate: { privacyVerified: true, budgets: { perSubjectDailyCNY: 0 }, requestLimits: { perMinute: 0, perDay: 0 } },
    thoughtScopeRules: { enabled: true },
  });
  const seen = [];
  const service = createThoughtSemanticRelateService({
    config: { ...config, aiCallLogs: { enabled: false }, routes: { thought_semantic_relate_v1: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 1400 } } },
    providers: new Map([["stub", { async complete(request) {
      seen.push(request.maxTokens);
      const body = JSON.parse(request.messages.at(-1).content);
      const parsed = validateRelateRequest({ ...makeRequest(body.schemaVersion, body.candidates.length), target: body.target, candidates: body.candidates });
      return stubCompletion(JSON.stringify(validOutput(parsed)));
    } }]]),
    adminLogStore: null, budgetStore: { beginOperation: () => ({ allowed: true }), settleOperation() {} }, contentModeration: null,
  });
  for (const [schemaVersion, count] of [[3, 3], [3, 8], [3, 12], [1, 2]]) {
    const result = await service.relate({ deviceId: "d", subjectId: "s", body: makeRequest(schemaVersion, count) });
    assert.equal(result.decisions.length, count);
  }
  assert.deepEqual(seen, [1400, 1400, 1880, 1400]);
});

test("并发：同一主体同时发 12 个不同关联请求，各结算一次、日账预留归零、已计 = 各次实际之和；同 operationId 并发只有一个在跑", async () => {
  const { createThoughtOrganizeBudgetStore } = await import("../src/thoughts/thoughtOrganizeBudgetStore.js");
  const database = createDatabase({ dbPath: ":memory:" });
  const budgetStore = createThoughtOrganizeBudgetStore(database.db);
  const inFlight = new Map(); // operationId → 是否已开始
  let concurrentPeak = 0;
  let running = 0;
  const service = createThoughtSemanticRelateService({
    config: { ...loadConfig(), aiCallLogs: { enabled: false }, thoughtScopeRules: { enabled: true },
      routes: { thought_semantic_relate_v1: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 1400 } } },
    providers: new Map([["stub", { async complete(request) {
      const body = JSON.parse(request.messages.at(-1).content);
      running += 1;
      concurrentPeak = Math.max(concurrentPeak, running);
      await new Promise((resolve) => setImmediate(resolve)); // 让并发请求交错
      running -= 1;
      // 模型入参只带 schemaVersion / target / candidates；补齐封套字段后走同一套校验
      const parsed = validateRelateRequest({ ...body, operationId: "op-stub-0001", textRevision: "rev-stub", engineVersion: "thought_semantic_v3.0" });
      return stubCompletion(JSON.stringify(validOutput(parsed)));
    } }]]),
    adminLogStore: null, budgetStore, contentModeration: null,
  });
  const results = await Promise.all(Array.from({ length: 12 }, (_, i) => service.relate({
    deviceId: "d", subjectId: "s",
    body: { ...makeRequest(3, 6), operationId: `opconc${i}abcdefgh`, target: { ref: "T0", text: `${makeRequest(1, 1).target.text}（第 ${i} 条）` } },
  }).then((value) => ({ ok: true, value }), (error) => ({ ok: false, error }))));
  assert.ok(results.every((result) => result.ok), JSON.stringify(results.filter((result) => !result.ok).map((result) => result.error.message)));
  assert.ok(concurrentPeak > 1, "请求确实交错执行");
  const rows = database.db.prepare("SELECT status, committed_micro FROM thought_organize_operations WHERE operation_id LIKE 'opconc%'").all();
  assert.equal(rows.length, 12);
  assert.ok(rows.every((row) => row.status === "completed"), "各结算一次");
  assert.equal(budgetStore.rejectStats().attempt_mismatch + budgetStore.rejectStats().not_running, 0, "无并发串账");
  const day = budgetStore.dailySnapshot("s");
  assert.equal(day.reservedMicro, 0, "并发结束后预留全部结算");
  assert.equal(day.committedMicro, rows.reduce((sum, row) => sum + row.committed_micro, 0), "日账守恒");

  // 同 operationId 并发：第二个被 409 拒绝，上游只调一次
  let sameCalls = 0;
  const gate = new Promise((resolve) => setTimeout(resolve, 5));
  const slow = createThoughtSemanticRelateService({
    config: { ...loadConfig(), aiCallLogs: { enabled: false }, routes: { thought_semantic_relate_v1: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 1400 } } },
    providers: new Map([["stub", { async complete(request) {
      sameCalls += 1;
      await gate;
      const body = JSON.parse(request.messages.at(-1).content);
      return stubCompletion(JSON.stringify(validOutput(validateRelateRequest({ ...body, operationId: "op-stub-0002", textRevision: "rev-stub", engineVersion: "thought_semantic_v3.0" }))));
    } }]]),
    adminLogStore: null, budgetStore, contentModeration: null,
  });
  const pair = await Promise.all([1, 2].map(() => slow.relate({ deviceId: "d", subjectId: "s", body: makeRequest(1, 2, { text: "今天跑步五公里。" }) })
    .then(() => "ok", (error) => error.status)));
  assert.deepEqual(pair.map(String).sort(), ["409", "ok"], "一个成功、一个 409 处理中");
  assert.equal(sameCalls, 1, "同 operationId 并发只调一次模型");
});

// ────────────────────────── 5. 滚动失败观测 ──────────────────────────

function rollingHarness(mode, { devSubjects = [] } = {}) {
  const database = createDatabase({ dbPath: ":memory:" });
  let time = 1_000_000;
  const config = { ...loadConfig().backgroundCost, relateRollingGuard: { ...loadConfig().backgroundCost.relateRollingGuard, mode } };
  const guard = createBackgroundCostGuard(database.db, config, () => time, { isDevSubject: (subject) => devSubjects.includes(subject) });
  return { guard, db: database.db, advance: (ms) => { time += ms; }, now: () => time };
}

const invalid = () => Object.assign(new GatewayError("MODEL_OUTPUT_INVALID", "x", 502));
const ok = () => ({ usage: { inputTokens: 100, outputTokens: 20 } });
/** 走 guard 的关联尝试；actionInvalid=true 时桩直接抛输出无效 */
const attempt = (h, subject, key, { actionInvalid = false, result } = {}) => h.guard.relateAttempt([subject, key], () => {
  if (actionInvalid) throw invalid();
  return Promise.resolve(result ?? ok());
});

/** 「失败-失败-成功」重复 n 轮：原有「连续 3 次失败暂停」永远凑不满，是线上持续花钱的形态 */
async function interleave(h, subject, rounds, { replay = false } = {}) {
  for (let round = 0; round < rounds; round += 1) {
    await assert.rejects(attempt(h, subject, `f${round}a`, { actionInvalid: true }), (error) => error.status === 502);
    await assert.rejects(attempt(h, subject, `f${round}b`, { actionInvalid: true }), (error) => error.status === 502);
    await attempt(h, subject, `s${round}`, replay ? { result: { usage: { inputTokens: 0, outputTokens: 0 } } } : {});
  }
}

test("滚动观测 shadow：失败-失败-成功 ×3 轮（穿插成功让连续计数永远清空）→ 只出统计、不拒绝", async () => {
  const h = rollingHarness("shadow");
  await interleave(h, "subj", 3);
  // 9 次真实调用里 6 次无效（= 2/3）触发阈值：shadow 模式只计数
  assert.equal(h.guard.relateRollingStats().shadowPauses, 1);
  assert.equal(h.guard.relateRollingStats().mode, "shadow");
  // shadow 不改变行为：下一次真实调用照常执行
  await attempt(h, "subj", "k-next");
  assert.equal(h.guard.relateRollingStats().enforcedPauses, 0);
});

test("滚动观测 enforce：达到阈值后 429 暂停、带 resetAt 与 scope；暂停到期自动恢复", async () => {
  const h = rollingHarness("enforce");
  // 2 轮 = 6 次真实调用、4 次无效（恰好 2/3）→ 在第 6 次调用后进入暂停
  await interleave(h, "subj", 2);
  await assert.rejects(attempt(h, "subj", "after"), (error) => {
    assert.equal(error.code, "BACKGROUND_RETRY_DEFERRED");
    assert.equal(error.status, 429);
    assert.equal(error.details.scope, "semantic_relate");
    assert.ok(Date.parse(error.details.resetAt) > h.now());
    return true;
  });
  assert.equal(h.guard.relateRollingStats().enforcedPauses, 1);
  // 暂停期间再失败也不重复计数
  // 暂停到期（15 分钟）后恢复；旧记录已滑出窗口，重新累计
  h.advance(15 * 60_000 + 1);
  await attempt(h, "subj", "resumed");
  assert.equal(h.guard.relateRollingStats().enforcedPauses, 1);
});

test("滚动观测：无效占比不足 2/3 不暂停；被拒绝/取消/上游错误不计入真实调用", async () => {
  const h = rollingHarness("enforce");
  for (let round = 0; round < 3; round += 1) {
    await assert.rejects(attempt(h, "subj", `f${round}`, { actionInvalid: true }));
    await attempt(h, "subj", `s${round}`);
  }
  // 6 次 3 无效 = 1/2：不触发
  for (const code of ["CLIENT_ABORTED", "UPSTREAM_TIMEOUT", "BUDGET_EXCEEDED"]) {
    await assert.rejects(h.guard.relateAttempt(["subj", code], () => {
      throw new GatewayError(code, "x", 499);
    }));
  }
  await attempt(h, "subj", "still-ok");
  assert.equal(h.guard.relateRollingStats().enforcedPauses, 0);
});

test("滚动观测与原有连续失败保护并存：5 分钟内连续 3 次无效仍由原规则先暂停（行为不变）", async () => {
  const h = rollingHarness("shadow");
  for (let i = 0; i < 3; i += 1) await assert.rejects(attempt(h, "subj", `f${i}`, { actionInvalid: true }), (error) => error.status === 502);
  // 第 4 次：原「连续 3 次失败暂停 15 分钟」先拦下，且这是 shadow 模式也保留的行为
  await assert.rejects(attempt(h, "subj", "f3"), (error) => {
    assert.equal(error.code, "BACKGROUND_RETRY_DEFERRED");
    assert.equal(error.details.scope, "semantic_relate");
    return true;
  });
  assert.equal(h.guard.relateRollingStats().shadowPauses, 0, "真实调用只有 3 次，滚动阈值未达");
});

test("滚动观测：仅重放命中（没有任何真实调用）不产生观测记录", async () => {
  const h = rollingHarness("enforce");
  for (let i = 0; i < 20; i += 1) await attempt(h, "subj", `replay${i}`, { result: { usage: { inputTokens: 0, outputTokens: 0 } } });
  assert.equal(h.guard.relateRollingStats().groupCount, 0);
});

test("滚动观测：主体、池、用途隔离——开发池的失败不影响生产池，也不影响分类简报", async () => {
  const h = rollingHarness("enforce", { devSubjects: ["dev-subj"] });
  await interleave(h, "dev-subj", 2);
  await assert.rejects(attempt(h, "dev-subj", "blocked"), (error) => error.status === 429);
  for (const subject of ["prod-subj", "another-dev"]) {
    await attempt(h, subject, "unaffected");
  }
  await h.guard.briefAttempt(["dev-subj", "brief"], () => Promise.resolve(ok()));
  assert.equal(h.guard.relateRollingStats().groupCount, 3, "dev-subj / prod-subj / another-dev 各一组，简报不入组");
});

test("滚动观测：off 模式零开销、不出统计；进程内状态有界", async () => {
  const h = rollingHarness("off");
  await interleave(h, "subj", 3);
  assert.equal(h.guard.relateRollingStats().groupCount, 0);
  const big = rollingHarness("shadow");
  for (let i = 0; i < 4200; i += 1) await attempt(big, `subj-${i}`, "k");
  assert.ok(big.guard.relateRollingStats().groupCount <= 4096, `groups=${big.guard.relateRollingStats().groupCount}`);
});

// ────────────────────────── 6. 分类简报证据失败细分 ──────────────────────────

test("简报证据细分：ref 来自移出笔记 / 序号 / 未知；引用来自移出笔记 / 跨成员拼接 / 改写 —— 均仍拒绝", () => {
  const body = {
    schemaVersion: 1, operationId: "op", engineVersion: "e",
    topic: { title: "跑步" },
    members: [
      { ref: "m1", text: "今天跑步五公里，配速比上月快了十五秒。", source: "user" },
      { ref: "m2", text: "空气炸锅烤鸡翅 200 度 18 分钟，很好吃。", source: "user" },
      { ref: "m3", text: "周三休息，拉伸了半小时。", source: "ai" },
    ],
    removals: [{ ref: "x1", text: "转载的一篇文章，不是我自己写的。" }],
  };
  const parsed = validateBriefRequest(body);
  const withEvidence = (evidence) => ({ brief: { definition: "跑步与健身的记录。", exclusions: [] }, evidence });
  const check = (evidence) => describeBriefEvidenceFailure(withEvidence(evidence), parsed);

  assert.equal(check([{ ref: "x1", quote: "转载的一篇文章" }]), "evidence_ref_not_allowed.ref_is_removal");
  assert.equal(check([{ ref: "0", quote: "今天跑步五公里" }]), "evidence_ref_not_allowed.ref_is_index");
  assert.equal(check([{ ref: 0, quote: "今天跑步五公里" }]), "evidence_ref_not_allowed.ref_is_index");
  assert.equal(check([{ ref: "GHOST", quote: "今天跑步五公里" }]), "evidence_ref_not_allowed.ref_unknown");
  assert.equal(check([{ ref: "m1", quote: "转载的一篇文章" }]), "quote_not_verbatim.quote_from_removal");
  assert.equal(check([{ ref: "m1", quote: "今天跑步五公里，配速比上月快了十五秒。空气炸锅烤鸡翅 200 度" }]), "quote_not_verbatim.quote_spans_members");
  assert.equal(check([{ ref: "m3", quote: "今天跑步五公里，空气炸锅烤鸡翅 200 度 18 分钟。" }]), "quote_not_verbatim.quote_spans_members");
  // 只来自单个其他成员、且比本成员原文还长
  assert.equal(check([{ ref: "m3", quote: "今天跑步五公里，配速比上月快了十五秒。" }]), "quote_not_verbatim.quote_longer_than_member");
  assert.equal(check([{ ref: "m1", quote: "今天跑了五公里，配速比上个月快了十五秒" }]), "quote_not_verbatim.quote_rewritten");
  // 真正合法的证据：细分返回 null，原校验通过
  assert.equal(describeBriefEvidenceFailure(withEvidence([{ ref: "m1", quote: "配速比上月快了十五秒" }]), parsed), null);
  assert.equal(validateBriefModelOutput(withEvidence([{ ref: "m1", quote: "配速比上月快了十五秒" }]), parsed).malformed, undefined);
});

test("简报对齐：换行、中文标点、大小写、Emoji 序列内的引用在排版微差下仍能回源；真实改写仍拒绝", () => {
  const text = "第一行 😊🎉\n第二行：「真的吗」……Yes! 跑步五公里。";
  const body = {
    schemaVersion: 1, operationId: "op", engineVersion: "e", topic: { title: "跑步" },
    members: [
      { ref: "m1", text, source: "user" },
      { ref: "m2", text: "别的笔记，重复短句。重复短句。", source: "user" },
      { ref: "m3", text: "再一条笔记。", source: "ai" },
    ],
  };
  const parsed = validateBriefRequest(body);
  const out = (quote) => ({ brief: { definition: "跑步记录。", exclusions: [] }, evidence: [{ ref: "m1", quote }, { ref: "m2", quote: "重复短句。" }] });
  // 换行被写成空格、弯引号变直引号、大小写不同：排版微差，回源到原文精确子串
  const okResult = validateBriefModelOutput(out("第二行：\"真的吗\"……yes! 跑步五公里。"), parsed);
  assert.equal(okResult.malformed, undefined);
  assert.equal(okResult.evidence[0].quote, "第二行：「真的吗」……Yes! 跑步五公里。");
  // 重复短句：引用回源到首次出现即可，不因重复而误判
  assert.equal(okResult.evidence[1].quote, "重复短句。");
  // Emoji 被改（去掉一个）= 内容差异：拒绝
  assert.equal(validateBriefModelOutput(out("第一行 😊"), parsed).malformed, undefined, "短于原文的逐字子串合法");
  assert.equal(validateBriefModelOutput(out("第一行 😊🎉🎉"), parsed).reason, "quote_not_verbatim");
});

// ────────────────────────── 7. 模板与版本 ──────────────────────────

test("模板：v2/v3 已含紧凑输出与全量覆盖要求并升级版本；v1 模板未动", () => {
  const v2 = getPrompt("thought_semantic_relate_v2");
  const v3 = getPrompt("thought_semantic_relate_v3");
  assert.equal(v2.version, 5);
  assert.equal(v3.version, 3);
  for (const prompt of [v2, v3]) {
    assert.match(prompt.content, /紧凑/);
    assert.match(prompt.content, /只写 candidateRef 与 relation/);
    assert.match(prompt.content, /通常不超过 40 字/);
    assert.match(prompt.content, /一个都不能漏/);
  }
  assert.equal(getPrompt("thought_semantic_relate_v1").version, 2);
  assert.doesNotMatch(getPrompt("thought_semantic_relate_v1").content, /紧凑/);
});

test("漏填 quote：schema ≥ 2 正向归属单候选降为 insufficient；schema 4 excludes_category 仍整批拒绝 quote_shape", () => {
  const parsedV3 = parsedOf(3, 3);
  const fullV3 = validOutput(parsedV3);
  const missingOnOne = fullV3.decisions.map((d, i) => (i === 0 ? { candidateRef: d.candidateRef, relation: "same_thread" } : d));
  const downgraded = validateRelateModelOutput({ decisions: missingOnOne }, parsedV3);
  assert.equal(downgraded.malformed, undefined);
  assert.equal(downgraded.decisions[0].relation, "insufficient");
  assert.equal(downgraded.decisions[0].quote, null);
  assert.equal(downgraded.decisions[1].relation, fullV3.decisions[1].relation);

  // 非字符串且非空的 quote 仍按 quote_shape 整批拒绝
  const badType = fullV3.decisions.map((d, i) => (i === 0 ? { ...d, quote: 123 } : d));
  assert.equal(validateRelateModelOutput({ decisions: badType }, parsedV3).reason, "quote_shape");

  // schema 4 excludes_category 缺 quote 必须整批拒绝，不降级
  const parsedV4 = parsedOf(4, 6);
  const userCategory = parsedV4.candidates.find((c) => c.definitionSource === "user");
  const fullV4 = validOutput(parsedV4, (d) => (d.candidateRef === userCategory.ref
    ? { candidateRef: d.candidateRef, relation: "excludes_category", representativeRef: "definition", representativeQuote: "纯转载不收" }
    : d));
  assert.equal(validateRelateModelOutput({ decisions: fullV4.decisions }, parsedV4).reason, "quote_shape");
});
