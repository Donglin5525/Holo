import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  splitIntoSpans, buildEvidenceSpans, buildSpanUserContent, validateSpanModelOutput,
  EVIDENCE_SPAN_MAX_UTF16, EVIDENCE_SPAN_VERSION, EVIDENCE_SPAN_DOWNGRADE_REASONS,
  applySurfaceOverlapGuard, hasSurfaceOverlap,
} from "../src/thoughts/evidenceSpans.js";
import { EVIDENCE_SPAN_PROMPTS } from "../src/thoughts/evidenceSpansPrompt.js";
import { validateRelateRequest, validateRelateModelOutput } from "../src/thoughts/semanticRelateSchema.js";
import { alignQuoteToSource, alignQuoteToSourceTolerant, stripQuoteWrapping } from "../src/thoughts/quoteAlignment.js";
import { alignQuoteToSource as alignLegacy } from "./fixtures/legacyQuoteAlignment.js";
import { completionReplayKey } from "../src/usage/completionReplayCache.js";
import { evaluateArms, ARMS, GUARDED_ARM, VERDICTS, estimateTokens, makeRng } from "./fixtures/thoughtSpanEval.js";
import {
  PLAN, COST_ASSUMPTION, buildRunPlan, estimatePlanCostMicro, usageCostMicro, runEvaluation,
  scoreRealOutput, gateVerdict, report, assertModelAllowed,
} from "./fixtures/thoughtSpanRealEval.mjs";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import defaultPrompts from "../src/prompts/defaultPrompts.json" with { type: "json" };

// 证据编号试验（C2 前置，2026-12-19）：切片、编号、回填、降级、与旧路径隔离、评分器自检。
// 全部合成数据。本文件不触达任何运行路径——试验模块未被任何 service 引用，默认关闭。

const RELATE = (over = {}) => validateRelateRequest({
  schemaVersion: 4, operationId: "op", textRevision: "rev", engineVersion: "v",
  target: { ref: "T0", text: "今天整理了票据。明天去报销。这周事情有点多，先把发票贴好再说。" },
  candidates: [
    { ref: "c1", title: "报销与票据", kind: "category", definitionSource: "user",
      definition: "收一切报销、发票、票据相关。纯公司团建发票不收。",
      representatives: [{ ref: "r1", text: "上个月报销了 300 块打车费。" }] },
    { ref: "c2", title: "跑步训练", kind: "thread", definitionSource: "none",
      representatives: [{ ref: "r2", text: "上周跑步五公里。" }] },
  ],
  ...over,
});

// ─────────────────────────── 切片 ───────────────────────────

test("切片：按句界切、连续覆盖、句末空白归前一片（任务书示例 T1=[0,8) T2=[8,14)）", () => {
  const text = "今天整理了票据。明天去报销。这周事情有点多，先把发票贴好再说。";
  const spans = splitIntoSpans(text);
  assert.deepEqual(spans.map(([s, e]) => text.slice(s, e)), ["今天整理了票据。", "明天去报销。", "这周事情有点多，先把发票贴好再说。"]);
  assert.deepEqual(spans[1], [8, 14], "选 T2 时服务端回填半开区间 [8,14)");
  // 空白与换行归前一片段尾部，下一片紧接其后
  const padded = splitIntoSpans("第一句。\n\n  第二句！\n");
  assert.deepEqual(padded.map(([s, e]) => "第一句。\n\n  第二句！\n".slice(s, e)), ["第一句。\n\n  ", "第二句！\n"]);
});

test("切片：超长句按次级边界再切，每片不超上限且不切断代理对", () => {
  const long = `${"这是一段没有句号的很长的话".repeat(4)}，后面还有逗号可以断开，再接一截没有标点的文字`.repeat(3);
  const spans = splitIntoSpans(long);
  let covered = 0;
  for (const [s, e] of spans) {
    assert.ok(e > s, "无空片");
    assert.ok(e - s <= EVIDENCE_SPAN_MAX_UTF16, `片长 ${e - s} 超过上限`);
    assert.equal(s, covered, "连续覆盖");
    covered = e;
    if (e < long.length) assert.ok(!(/[\uD800-\uDBFF]/.test(long.charAt(e - 1)) && /[\uDC00-\uDFFF]/.test(long.charAt(e))), "不切断代理对");
  }
  assert.equal(covered, long.length);
});

test("切片：任意输入都收敛且不越界（合成模糊检查）", () => {
  const rng = makeRng("spans-fuzz");
  const pieces = ["。", "！", "？", "；", "\n", "\r\n", "，", "、", " ", "\t", "…", "汉", "a", "📝", "👨‍👩‍👧", "é", "\u0301", "𠀀", "OK", "“", "”"];
  for (let n = 0; n < 1500; n++) {
    let text = "";
    const len = Math.floor(rng() * 200);
    for (let i = 0; i < len; i++) text += pieces[Math.floor(rng() * pieces.length)];
    for (const max of [2, 7, 30, 120]) {
      const spans = splitIntoSpans(text, max);
      if (!text.length) { assert.deepEqual(spans, []); continue; }
      assert.equal(spans[0][0], 0);
      assert.equal(spans.at(-1)[1], text.length);
      for (let i = 0; i < spans.length; i++) {
        const [s, e] = spans[i];
        assert.ok(e > s && e <= text.length, "无空片、不越界");
        if (i > 0) assert.equal(spans[i - 1][1], s, "连续");
        assert.ok(e - s <= max, "不超上限");
      }
    }
  }
});

// ─────────────────────────── 编号表与模型输入 ───────────────────────────

test("编号表：目标 T*、候选依据 D*、代表 R*，编号按请求顺序稳定，来源与归属可查", () => {
  const request = RELATE();
  const spans = buildEvidenceSpans(request);
  assert.deepEqual(spans.target.map((s) => s.id), ["T1", "T2", "T3"]);
  assert.deepEqual(spans.candidates[0].definition.map((s) => s.id), ["D1.1", "D1.2"]);
  assert.deepEqual(spans.candidates[0].representatives[0].spans.map((s) => s.id), ["R1.1.1"]);
  assert.deepEqual(spans.candidates[1].definition.map((s) => s.id), ["D2.1"], "无定义无摘要的 thread 候选以标题为依据");
  assert.equal(spans.index.get("R1.1.1").candidateRef, "c1");
  assert.equal(spans.index.get("R1.1.1").representativeRef, "r1");
  assert.equal(spans.index.get("D1.2").side, "definition");
  // 稳定：同一请求两次构建编号完全一致
  assert.deepEqual(buildEvidenceSpans(request), spans);
});

test("模型输入：原文只出现一次，带编号，不含 operationId / textRevision", () => {
  const request = RELATE({ operationId: "op-secret-9f3a", textRevision: "rev-secret" });
  const content = buildSpanUserContent(request, buildEvidenceSpans(request));
  const parsed = JSON.parse(content);
  assert.equal(parsed.evidenceStyle, EVIDENCE_SPAN_VERSION);
  assert.deepEqual(parsed.target.spans.map((s) => s.id), ["T1", "T2", "T3"]);
  assert.equal(parsed.target.spans.map((s) => s.text).join(""), request.target.text);
  assert.ok(!content.includes("op-secret-9f3a") && !content.includes("rev-secret"));
});

// ─────────────────────────── 回填与校验 ───────────────────────────

test("回填：选编号 → 服务端回填原文与 UTF-16 范围，形状与旧路径逐字段一致", () => {
  const request = RELATE();
  const spans = buildEvidenceSpans(request);
  const result = validateSpanModelOutput({ decisions: [
    { candidateRef: "c1", relation: "excludes_category", evidenceSpan: "T2", representativeSpan: "D1.2" },
    { candidateRef: "c2", relation: "none" },
  ] }, request, spans);
  assert.equal(result.malformed, undefined);
  assert.deepEqual(result.decisions, [{
    candidateRef: "c1", relation: "excludes_category",
    quote: "明天去报销。", rangeUTF16: [8, 14], representativeRef: "definition", representativeQuote: "纯公司团建发票不收。",
  }, { candidateRef: "c2", relation: "none", quote: null, rangeUTF16: null }]);
  assert.deepEqual(result.downgrades, []);
});

test("回填：same_thread 需要 sharedSubject，代表侧回填该条目 ref 与句片原文", () => {
  const request = RELATE({ candidates: [{ ref: "c2", title: "跑步训练", kind: "thread", definitionSource: "none",
    representatives: [{ ref: "r2", text: "上周跑步五公里。配速稳了。" }] }] });
  const result = validateSpanModelOutput({ decisions: [
    { candidateRef: "c2", relation: "same_thread", evidenceSpan: "T1", representativeSpan: "R1.1.2", sharedSubject: "个人跑步" },
  ] }, request);
  assert.deepEqual(result.decisions[0], {
    candidateRef: "c2", relation: "same_thread", quote: "今天整理了票据。", rangeUTF16: [0, 8],
    representativeRef: "r2", representativeQuote: "配速稳了。", sharedSubject: "个人跑步",
  });
  // 缺 sharedSubject → 维持既有契约整批拒绝
  assert.equal(validateSpanModelOutput({ decisions: [
    { candidateRef: "c2", relation: "same_thread", evidenceSpan: "T1", representativeSpan: "R1.1.1" },
  ] }, request).reason, "shared_subject_missing");
});

test("降级：编号不存在 / 不属于本候选 / 缺失 → 该候选待定，其他候选不受影响，不纠猜不伪造", () => {
  const request = RELATE();
  const spans = buildEvidenceSpans(request);
  const D = EVIDENCE_SPAN_DOWNGRADE_REASONS;
  const cases = [
    ["T99", "D1.1", D.targetSpanInvalid],      // 目标编号不存在
    ["D1.1", "D1.1", D.targetSpanInvalid],     // 把依据编号当目标证据
    ["T1", "D2.1", D.representativeSpanInvalid], // 主题侧编号属于别的候选
    ["T1", "R2.1.1", D.representativeSpanInvalid],
    ["T1", undefined, D.representativeSpanMissing],
    [undefined, "D1.1", D.targetSpanMissing],
  ];
  for (const [evidenceSpan, representativeSpan, reason] of cases) {
    const result = validateSpanModelOutput({ decisions: [
      { candidateRef: "c1", relation: "fits_category", evidenceSpan, representativeSpan },
      { candidateRef: "c2", relation: "none" },
    ] }, request, spans);
    assert.equal(result.malformed, undefined, JSON.stringify([evidenceSpan, representativeSpan]));
    assert.deepEqual(result.decisions[0], { candidateRef: "c1", relation: "insufficient", quote: null, rangeUTF16: null });
    assert.deepEqual(result.decisions[1], { candidateRef: "c2", relation: "none", quote: null, rangeUTF16: null });
    assert.deepEqual(result.downgrades, [{ candidateRef: "c1", requested: "fits_category", reason }]);
  }
});

test("不降低标准：结构错误、交叉约束、v4 排除证据缺失、偷带 confidence 仍整批拒绝", () => {
  const request = RELATE();
  const check = (decisions) => validateSpanModelOutput({ decisions }, request);
  assert.equal(check([{ candidateRef: "nope", relation: "none" }, { candidateRef: "c2", relation: "none" }]).reason, "candidate_ref_not_allowed");
  assert.equal(check([{ candidateRef: "c1", relation: "same_thread", evidenceSpan: "T1", representativeSpan: "D1.1", sharedSubject: "x" }, { candidateRef: "c2", relation: "none" }]).reason, "relation_cross_kind");
  assert.equal(check([{ candidateRef: "c2", relation: "fits_category", evidenceSpan: "T1", representativeSpan: "R2.1.1" }, { candidateRef: "c1", relation: "none" }]).reason, "relation_cross_kind");
  // 关系与 kind 不符、且主题侧编号又指到别的候选：按编号无效降级为待定，不产生归属
  assert.deepEqual(check([{ candidateRef: "c2", relation: "fits_category", evidenceSpan: "T1", representativeSpan: "R1.1.1" }, { candidateRef: "c1", relation: "none" }]).decisions[0],
    { candidateRef: "c2", relation: "insufficient", quote: null, rangeUTF16: null });
  assert.equal(check([{ candidateRef: "c1", relation: "excludes_category", evidenceSpan: "T1", representativeSpan: "R1.1.1" }, { candidateRef: "c2", relation: "none" }]).reason, "excludes_category_evidence_incomplete");
  assert.equal(check([{ candidateRef: "c1", relation: "excludes_category", evidenceSpan: "T99", representativeSpan: "D1.2" }, { candidateRef: "c2", relation: "none" }]).reason, "excludes_category_evidence_incomplete");
  assert.equal(check([{ candidateRef: "c1", relation: "none", confidence: 0.9 }, { candidateRef: "c2", relation: "none" }]).reason, "confidence_forbidden");
  assert.equal(check([{ candidateRef: "c1", relation: "maybe" }, { candidateRef: "c2", relation: "none" }]).reason, "relation_enum");
  assert.equal(check([{ candidateRef: "c1", relation: "none" }]).reason, "decisions_missing");
  // 回填结果与「模型直接抄对原文」的旧路径结果逐字段相同
  const filled = validateSpanModelOutput({ decisions: [
    { candidateRef: "c1", relation: "fits_category", evidenceSpan: "T1", representativeSpan: "R1.1.1" },
    { candidateRef: "c2", relation: "none" },
  ] }, request).decisions;
  const legacy = validateRelateModelOutput({ decisions: [
    { candidateRef: "c1", relation: "fits_category", quote: "今天整理了票据。", rangeUTF16: [0, 8], representativeRef: "r1", representativeQuote: "上个月报销了 300 块打车费。" },
    { candidateRef: "c2", relation: "none" },
  ] }, request).decisions;
  assert.deepEqual(filled, legacy);
});

test("重复文本：同一句出现多次时按首次出现位置回填，证据文本相同不产生歧义", () => {
  const request = RELATE({ target: { ref: "T0", text: "明天去报销。今天先不弄。明天去报销。" },
    candidates: [{ ref: "c2", title: "报销", kind: "thread", definitionSource: "none", representatives: [{ ref: "r2", text: "报销流程改了。" }] }] });
  const spans = buildEvidenceSpans(request);
  assert.deepEqual(spans.target.map((s) => s.id), ["T1", "T2", "T3"]);
  const first = validateSpanModelOutput({ decisions: [{ candidateRef: "c2", relation: "same_thread", evidenceSpan: "T1", representativeSpan: "R1.1.1", sharedSubject: "报销" }] }, request, spans).decisions[0];
  const third = validateSpanModelOutput({ decisions: [{ candidateRef: "c2", relation: "same_thread", evidenceSpan: "T3", representativeSpan: "R1.1.1", sharedSubject: "报销" }] }, request, spans).decisions[0];
  assert.deepEqual(third, first, "选第二次出现与选第一次回填相同：文本一致，位置取首次");
  assert.deepEqual(first.rangeUTF16, [0, 6]);
});

test("Unicode 边界：emoji / 组合字符 / 扩展字 / 恰 120 与 121 单位的片段都能回填且不切断字符", () => {
  const build = (sentence) => {
    const request = RELATE({ target: { ref: "T0", text: sentence },
      candidates: [{ ref: "c2", title: "记录", kind: "thread", definitionSource: "none", representatives: [{ ref: "r2", text: "记一笔。" }] }] });
    return { request, result: validateSpanModelOutput({ decisions: [{ candidateRef: "c2", relation: "same_thread", evidenceSpan: "T1", representativeSpan: "R1.1.1", sharedSubject: "记录" }] }, request) };
  };
  const exactly120 = `${"汉".repeat(117)}📝。`;
  assert.equal(exactly120.length, 120);
  for (const sentence of ["今天跑了五公里📝。", "带👨‍👩‍👧去爬山了。", "认了个字：𠀀。", "复习了 café 这个词。", exactly120]) {
    const { request, result } = build(sentence);
    assert.equal(result.malformed, undefined, sentence);
    assert.equal(result.decisions[0].quote, sentence);
    assert.deepEqual(result.decisions[0].rangeUTF16, [0, sentence.length]);
    assert.ok(!/[\uD800-\uDBFF]$/.test(result.decisions[0].quote), "引用不以孤立高代理结尾");
  }
  // 超过引用上限：在 emoji 之前的安全边界分成两片，第一片不含半个代理对
  const long122 = `${"汉".repeat(119)}📝。`;
  assert.equal(long122.length, 122);
  const { request, result } = build(long122);
  assert.deepEqual(buildEvidenceSpans(request).target.map((span) => [span.start, span.end]), [[0, 119], [119, 122]]);
  assert.equal(result.decisions[0].quote, "汉".repeat(119), "emoji 整段归下一片，不留下半个代理对");
  assert.deepEqual(result.decisions[0].rangeUTF16, [0, 119]);
});

// ─────────────────────────── 旧路径对齐扩展 ───────────────────────────

test("候选改动（线上未启用）：容忍版对齐能救回引号包裹与首尾省略号，回填的是不含包装的原文精确子串", () => {
  const source = "今天整理了票据。明天去报销。";
  for (const quote of ["“明天去报销。”", "\"明天去报销。\"", "『明天去报销。』", "「明天去报销。」", "…明天去报销。", "明天去报销。…", "  …“明天去报销。”…  "]) {
    assert.equal(alignQuoteToSourceTolerant(quote, source), "明天去报销。", quote);
    assert.equal(alignLegacy(quote, source), null, `基线对齐器对不上（证明这是新增能力）: ${quote}`);
    assert.equal(alignQuoteToSource(quote, source), null, `线上入口行为未变: ${quote}`);
  }
  assert.equal(stripQuoteWrapping("“明天去报销。”"), "明天去报销。");
  assert.equal(stripQuoteWrapping("…"), null);
  assert.equal(stripQuoteWrapping(42), null);
});

test("候选改动：内容性差异仍拒绝；原文自带的引号精确命中优先，不被误剥", () => {
  const source = "他说：“明天去报销。”明天再说。";
  assert.equal(alignQuoteToSourceTolerant("“明天去报销。”", source), "“明天去报销。”", "原文确实含引号时原样返回");
  assert.equal(alignQuoteToSourceTolerant("ok.", "done ok. now"), "ok.");
  for (const quote of ["明天报销去。", "明日去报销。", "今天整理了票据。…明天去报销。", "明天要去报销。", "下周三之前要交报销单"]) {
    assert.equal(alignQuoteToSourceTolerant(quote, "今天整理了票据。明天去报销。"), null, quote);
  }
});

test("线上对齐入口与基线逐函数一致；三个校验器引用的仍是线上入口", () => {
  const current = readFileSync(new URL("../src/thoughts/quoteAlignment.js", import.meta.url), "utf8");
  const baseline = readFileSync(new URL("./fixtures/legacyQuoteAlignment.js", import.meta.url), "utf8");
  const body = (text) => text.slice(text.indexOf("export function alignQuoteToSource("), text.indexOf("\n}\n", text.indexOf("export function alignQuoteToSource(")) + 3);
  assert.equal(body(current), body(baseline), "alignQuoteToSource 必须与基线 c7cf40ff9 完全相同");
  for (const file of ["categoryBriefSchema.js", "topicInsightSchema.js", "semanticRelateSchema.js"]) {
    const source = readFileSync(new URL(`../src/thoughts/${file}`, import.meta.url), "utf8");
    assert.ok(source.includes('import { alignQuoteToSource } from "./quoteAlignment.js"'), `${file} 应继续使用线上入口`);
    assert.ok(!source.includes("alignQuoteToSourceTolerant"), `${file} 不得提前换用容忍版`);
  }
});

// ─────────────────────────── 隔离与默认关闭 ───────────────────────────

test("隔离：试验结果与旧路径的重放键不同；请求规则版本与试验版本互不相同", () => {
  const request = { purpose: "thought_semantic_relate_v1", model: "m", messages: [{ role: "user", content: "相同证据" }] };
  const base = completionReplayKey({ deviceId: "d", subject: "s", request });
  assert.notEqual(completionReplayKey({ deviceId: "d", subject: "s", request, namespace: EVIDENCE_SPAN_VERSION }), base);
});

test("默认关闭：试验 Prompt 草稿未登记进 Prompt 注册表，运行路径引用不到", () => {
  const registryText = readFileSync(new URL("../src/prompts/promptRegistry.js", import.meta.url), "utf8");
  const defaults = readFileSync(new URL("../src/prompts/defaultPrompts.json", import.meta.url), "utf8");
  for (const text of [registryText, defaults]) {
    assert.ok(!text.includes("evidenceSpan"), "Prompt 登记表不得出现试验字段");
    assert.ok(!text.includes("span_ids"), "Prompt 登记表不得出现试验版本");
  }
  // 没有任何 service 引用试验模块；护栏函数也没有任何运行路径引用（含 AI1 接线后的 app.js）
  for (const file of ["categoryBriefService.js", "semanticRelateService.js", "topicInsightService.js", "organizeService.js", "followupService.js"]) {
    const source = readFileSync(new URL(`../src/thoughts/${file}`, import.meta.url), "utf8");
    assert.ok(!source.includes("evidenceSpans"), `${file} 不得引用试验模块`);
  }
  for (const file of ["../src/app.js", "../src/usage/backgroundCostGuard.js", "../src/usage/completionReplayCache.js"]) {
    const source = readFileSync(new URL(file, import.meta.url), "utf8");
    assert.ok(!/applySurfaceOverlapGuard|hasSurfaceOverlap|alignQuoteToSourceTolerant|validateSpanModelOutput|EVIDENCE_SPAN_PROMPTS/.test(source),
      `${file} 不得引用试验路径或候选改动`);
  }
  assert.equal(Object.keys(EVIDENCE_SPAN_PROMPTS).length, 2, "只覆盖线上在用的 schema 3 与 4");
});

// ─────────────────────────── 合成标注集与评分器 ───────────────────────────

const { cases } = JSON.parse(readFileSync(new URL("./fixtures/thoughtSpanCases.json", import.meta.url), "utf8"));

test("标注集：150 条 = 120 调参 + 30 未调参，六类各 20 + 5，id 唯一，请求合法，标注编号存在", () => {
  assert.equal(cases.length, 150);
  const count = (group, category) => cases.filter((c) => c.group === group && (!category || c.category === category)).length;
  for (const category of ["positive", "hard_negative", "insufficient_evidence", "user_exclusion", "repeated_text", "unicode_boundary"]) {
    assert.equal(count("tune", category), 20, category);
    assert.equal(count("holdout", category), 5, category);
  }
  assert.equal(new Set(cases.map((c) => c.id)).size, 150);
  for (const testCase of cases) {
    const request = validateRelateRequest(testCase.request);
    const spans = buildEvidenceSpans(request);
    for (const [ref, label] of Object.entries(testCase.labels)) {
      assert.ok(request.candidates.some((c) => c.ref === ref), `${testCase.id} 标注了不存在的候选`);
      for (const id of [...(label.allowedTargetSpans ?? []), ...(label.forbiddenTargetSpans ?? []), ...(label.allowedRepSpans ?? [])]) {
        assert.ok(spans.index.has(id), `${testCase.id} 标注编号 ${id} 不存在`);
      }
      if (label.shouldCommit) assert.ok(label.allowedRelations.some((r) => ["same_thread", "fits_category", "excludes_category"].includes(r)));
    }
  }
});

test("评分器自检：语义全对时三臂都没有错误归属、没有规则越权", () => {
  const report = evaluateArms({ cases });
  for (const arm of ARMS) {
    const m = report[arm].overall;
    assert.equal(m.falseCommit, 0, arm);
    assert.equal(m.wrongEvidenceCommit, 0, arm);
    assert.equal(m.ruleViolations, 0, arm);
  }
});

test("评分器自检：注入判断错误与选错证据后能抓到「编号对了语义不对」与规则越权", () => {
  const report = evaluateArms({ cases, relationErrorRate: 0.2, evidenceErrorRate: 0.2 });
  for (const arm of ARMS) {
    const m = report[arm].overall;
    assert.ok(m.wrongEvidenceCommit > 0, `${arm} 应抓到证据无关的归属`);
    assert.ok(m.missedCommit > 0, `${arm} 应抓到漏归属`);
  }
  // 扩展对齐与编号路径让更多输出有效，模型的判断错误因此更多地落库——评分器必须能抓到它们
  for (const arm of ["extended_align", "span_ids"]) {
    const m = report[arm].overall;
    assert.ok(m.falseCommit > 0, `${arm} 应抓到错误归属`);
    assert.ok(m.ruleViolations > 0, `${arm} 应抓到违反用户规则`);
  }
  // 机制事实：原版路径下这些批次多半被抄写错误整批吞掉，错误判断没机会落库。
  // 这正是「错误强归属数量不增加」必须按落库绝对数卡、且只能在真实评测里验证的原因。
  const legacy = report.legacy.overall;
  const spans = report.span_ids.overall;
  assert.ok(legacy.validRate < spans.validRate, "编号路径的有效输出率更高");
  assert.ok(legacy.falseCommit + legacy.wrongEvidenceCommit <= spans.falseCommit + spans.wrongEvidenceCommit,
    "同样的判断错误率下，落库的错误归属数不会因为机制而变少");
});

test("机制对照（判断全对，只测证据机制）：编号路径引用失败为零，扩展对齐不高于原版", () => {
  const report = evaluateArms({ cases });
  const legacy = report.legacy.overall;
  const extended = report.extended_align.overall;
  const spans = report.span_ids.overall;
  assert.equal(spans.quoteFailedBatches, 0, "证据编号路径不再有抄写环节，引用失败为零");
  assert.equal(spans.falseCommit, 0);
  assert.equal(spans.wrongEvidenceCommit, 0);
  assert.ok(extended.quoteFailedBatches < legacy.quoteFailedBatches, "扩展对齐消除包装类失败");
  assert.ok(legacy.quoteFailedBatches > 0, "基线对齐器在同样的输出下确有失败");
  // 两个旧臂收到逐字相同的模型输出：输入 token 必须相同
  assert.equal(legacy.inputTokens, extended.inputTokens);
  assert.equal(legacy.outputTokens, extended.outputTokens);
  // 试验臂不靠「大量返回证据不足」取胜：待定数不高于旧臂
  assert.ok(spans.missedCommit <= legacy.missedCommit);
  // 试验臂输出不含抄写的原文，估算输出 token 更少（方向性结论，真实值以评测 usage 为准）
  assert.ok(spans.outputTokens < legacy.outputTokens);
});

test("分场景展示分母：六类各自的批次与候选数都对得上，未调参集单独成表", () => {
  const report = evaluateArms({ cases });
  for (const arm of ARMS) {
    const categories = Object.keys(report[arm].byCategory);
    assert.equal(categories.length, 6);
    assert.equal(Object.values(report[arm].byCategory).reduce((n, m) => n + m.batches, 0), report[arm].overall.batches);
  }
  const holdout = evaluateArms({ cases: cases.filter((c) => c.group === "holdout") });
  assert.equal(holdout.span_ids.overall.batches, 30);
  assert.equal(holdout.span_ids.overall.quoteFailedBatches, 0);
});

test("token 估算只用于相对比较，量级合理", () => {
  assert.ok(estimateTokens("汉".repeat(100)) > estimateTokens("a".repeat(100)));
  assert.equal(estimateTokens(""), 0);
});

// ─────────────────── 真实模型对照评测脚本的闸门（全程用替身，不调真实模型） ───────────────────

const REAL_EVAL_SCRIPT = fileURLToPath(new URL("./fixtures/thoughtSpanRealEval.mjs", import.meta.url));

test("评测方案：150 条样例 = 540 次调用（旧路径 150 + 编号路径 调参 3 轮 360 + 未调参 1 轮 30），预估 ¥12.49", () => {
  const runs = buildRunPlan(cases);
  assert.equal(runs.length, 540);
  assert.equal(runs.filter((r) => r.arm === "legacy").length, 150);
  assert.equal(runs.filter((r) => r.arm === "span_ids").length, 390);
  assert.equal(runs.filter((r) => r.arm === "span_ids" && r.round === 3).length, 120, "第 3 轮只跑调参集");
  const estimate = estimatePlanCostMicro(runs);
  assert.equal(estimate.micro, 540 * (5477 * 3 + 745 * 9), "540 × (5477×3 + 745×9) micro-CNY");
  assert.equal(estimate.micro, 12_493_440);
  assert.ok(estimate.micro < 15_000_000, "低于申请上限 ¥15");
});

test("评测闸门：不带 --run 只打印方案、不调用模型；带 --run 缺确认或上限不足都拒绝执行", () => {
  const dry = spawnSync(process.execPath, [REAL_EVAL_SCRIPT], { encoding: "utf8" });
  assert.equal(dry.status, 0);
  assert.match(dry.stdout, /计划调用 540 次/);
  assert.match(dry.stdout, /未调用任何模型/);
  const noConfirm = spawnSync(process.execPath, [REAL_EVAL_SCRIPT, "--run"], { encoding: "utf8" });
  assert.equal(noConfirm.status, 1);
  assert.match(noConfirm.stderr, /缺少 --i-approve-real-model-calls/);
  const lowCap = spawnSync(process.execPath, [REAL_EVAL_SCRIPT, "--run", "--i-approve-real-model-calls", "--approve-cost-limit", "5"], { encoding: "utf8" });
  assert.equal(lowCap.status, 1);
  assert.match(lowCap.stderr, /低于预估/);
});

test("评测闸门：DeepSeek 只放行字面 deepseek-flash，其余带 deepseek 的名字一律拒绝；其他厂商不受限", () => {
  // 红线字面是「只允许 deepseek-flash」：带版本号的 flash 变体也不自行放行
  for (const model of ["deepseek-v4-pro", "deepseek-pro", "deepseek-reasoner", "DeepSeek-V4-Pro", "deepseek-v4-flash", "deepseek-flash-001"]) {
    assert.throws(() => assertModelAllowed(model), /只允许 deepseek-flash/, model);
  }
  for (const model of ["deepseek-flash", "DeepSeek-Flash", "qwen3.7-flash", "holo-mock"]) assert.doesNotThrow(() => assertModelAllowed(model), model);
});

function fakeModel({ usage = { prompt_tokens: 300, completion_tokens: 80 }, output }) {
  const seen = [];
  const complete = async (request) => {
    seen.push(request);
    const user = JSON.parse(request.messages.at(-1).content);
    const content = typeof output === "function" ? output(user, request) : output;
    return { choices: [{ index: 0, message: { role: "assistant", content }, finish_reason: "stop" }], usage: typeof usage === "function" ? usage() : usage };
  };
  return { seen, complete };
}

test("评测闸门：费用到达上限立即停止；调用数到达上限立即停止；已完成的不重复调用", async () => {
  const subset = cases.slice(0, 12);
  const base = { maxCalls: 10_000, maxCostMicro: 10_000_000 };
  // ① 费用硬停：每次调用都花 ¥1，上限 ¥3 → 第 3 次之后停（第 4 次开始前预判会超）
  const pricey = fakeModel({ usage: { prompt_tokens: 0, completion_tokens: 0 } });
  pricey.complete = async () => ({ choices: [{ message: { content: '{"decisions":[]}' } }], usage: { prompt_tokens: 333_333, completion_tokens: 0 } });
  const costRun = await runEvaluation({ cases: subset, complete: pricey.complete, limits: { ...base, maxCostMicro: 1_000_000 } });
  assert.equal(costRun.stoppedBy, "maxCost");
  assert.equal(costRun.calls, 1, "每次 ¥1、上限 ¥1：跑完第 1 次即停");
  // ② 调用数硬停
  const counting = fakeModel({ output: '{"decisions":[]}' });
  const callRun = await runEvaluation({ cases: subset, complete: counting.complete, limits: { ...base, maxCalls: 3 } });
  assert.equal(callRun.calls, 3);
  assert.equal(callRun.stoppedBy, "maxCalls");
  // ③ 断点续跑：前 3 条已完成 → 不再调用，从第 4 条继续
  const doneKeys = new Set(buildRunPlan(subset).slice(0, 3).map((r) => `${r.caseId}|${r.arm}|${r.round}`));
  const resumed = fakeModel({ output: '{"decisions":[]}' });
  const resumeRun = await runEvaluation({ cases: subset, complete: resumed.complete, limits: base, isDone: (key) => doneKeys.has(key) });
  assert.equal(resumeRun.stoppedBy, null);
  assert.equal(resumeRun.calls, buildRunPlan(subset).length - 3);
  for (const request of resumed.seen) assert.ok(request.messages.length === 2 && request.messages[0].role === "system");
});

test("评测评分：旧路径一次输出同时按原版对齐与扩展对齐各评一次；两臂发送的 system prompt 不同", async () => {
  const testCase = cases.find((c) => c.id === "positive-tune-s1-plain");
  const request = validateRelateRequest(testCase.request);
  const spans = buildEvidenceSpans(request);
  const label = testCase.labels.c1;
  const targetSpan = spans.index.get(label.allowedTargetSpans[0]);
  const quote = request.target.text.slice(targetSpan.start, targetSpan.end).trim();
  // 旧格式输出，引用带引号包裹：原版对齐整批失败，扩展对齐能救回
  const legacyOutput = JSON.stringify({ decisions: [{ candidateRef: "c1", relation: "same_thread", quote: `“${quote}”`, rangeUTF16: [0, quote.length],
    representativeRef: request.candidates[0].representatives[0].ref, representativeQuote: request.candidates[0].representatives[0].text, sharedSubject: "跑步" }] });
  const { parsed, scored } = scoreRealOutput({ arm: "legacy", testCase, request, spans, content: legacyOutput });
  assert.equal(parsed, true);
  assert.deepEqual(scored.map((s) => s.arm), ["legacy", "extended_align"]);
  assert.equal(scored[0].batchValid, false);
  assert.equal(scored[0].reason, "quote_not_verbatim");
  assert.equal(scored[1].batchValid, true);
  assert.equal(scored[1].rows[0].verdict, VERDICTS.correctCommit);
  // 编号格式输出
  const spanOutput = JSON.stringify({ decisions: [{ candidateRef: "c1", relation: "same_thread", evidenceSpan: label.allowedTargetSpans[0],
    representativeSpan: label.allowedRepSpans[0], sharedSubject: "跑步" }] });
  const spanScored = scoreRealOutput({ arm: "span_ids", testCase, request, spans, content: spanOutput });
  assert.deepEqual(spanScored.scored.map((s) => s.arm), ["span_ids"]);
  assert.equal(spanScored.scored[0].rows[0].verdict, VERDICTS.correctCommit);
  assert.equal(scoreRealOutput({ arm: "span_ids", testCase, request, spans, content: "不是 JSON" }).parsed, false);
  // 两臂实际发给模型的 system prompt 确实不同
  const model = fakeModel({ output: (user) => user.evidenceStyle ? spanOutput : legacyOutput });
  await runEvaluation({ cases: [testCase], plan: { legacyRounds: 1, spanTuneRounds: 1, spanHoldoutRounds: 1 }, complete: model.complete,
    limits: { maxCalls: 99, maxCostMicro: 99_000_000 } });
  const systems = model.seen.map((r) => r.messages[0].content);
  assert.equal(systems.length, 2);
  assert.ok(systems[0].includes("逐字连续复制 quote") && !systems[0].includes("evidenceSpan"), "旧臂用线上登记的模板");
  assert.ok(systems[1].includes("evidenceSpan") && systems[1].includes("编号正确不等于语义正确"), "编号臂用试验草稿");
  assert.ok(systems.every((text) => text.startsWith(defaultPrompts._persona_preamble ?? "")), "两臂都带人格前缀");
});

test("评测准入：按落库的错误归属绝对数卡；基线引用失败为 0 时不可宣称提升", () => {
  const make = (over) => ({ quoteFailureRate: 0.4, landedWrongCommits: 1, wrongEvidenceCommits: 1, falseCommits: 0, ruleViolations: 0,
    coverage: 0.8, validBatches: 100, costMicro: 2_300_000, missedCommits: 10, shouldCommitCandidates: 100, ...over });
  assert.equal(gateVerdict({ baseline: make({}), candidate: make({ quoteFailureRate: 0.1, landedWrongCommits: 1, wrongEvidenceCommits: 1, coverage: 0.9 }) }).pass, true);
  const more = gateVerdict({ baseline: make({}), candidate: make({ quoteFailureRate: 0, landedWrongCommits: 13, wrongEvidenceCommits: 13 }) });
  assert.equal(more.pass, false, "失败率降到 0 但错误归属从 1 变 13：不通过");
  assert.equal(more.checks[1].pass, false);
  const zeroBase = gateVerdict({ baseline: make({ quoteFailureRate: 0 }), candidate: make({ quoteFailureRate: 0 }) });
  assert.equal(zeroBase.checks[0].pass, "基线为 0，不可宣称提升");
  assert.equal(zeroBase.pass, false);
  const pending = gateVerdict({ baseline: make({}), candidate: make({ quoteFailureRate: 0, missedCommits: 60 }) });
  assert.equal(pending.checks.at(-1).pass, false, "靠大量返回待定刷出来的提升不通过");
  const rules = gateVerdict({ baseline: make({}), candidate: make({ quoteFailureRate: 0, ruleViolations: 1 }) });
  assert.equal(rules.checks[2].detail, "1");
  assert.equal(rules.pass, false);
});

test("评测报告：汇总表第一项就是落到结果里的错误归属数，并按调参 / 未调参与六类场景分列", async () => {
  const subset = cases.filter((c) => c.id.endsWith("-plain"));
  const model = fakeModel({ output: (user) => JSON.stringify(user.evidenceStyle ? { decisions: [] } : { decisions: [] }) });
  const { results } = await runEvaluation({ cases: subset, plan: { legacyRounds: 1, spanTuneRounds: 1, spanHoldoutRounds: 1 }, complete: model.complete,
    limits: { maxCalls: 999, maxCostMicro: 99_000_000 } });
  const summary = report(results, subset);
  assert.deepEqual(Object.keys(summary.overall), [...ARMS]);
  for (const arm of ARMS) {
    assert.ok("landedWrongCommits" in summary.overall[arm]);
    assert.equal(summary.overall[arm].batches, subset.length);
  }
  assert.deepEqual(Object.keys(summary.byGroup), ["tune", "holdout"]);
  assert.equal(Object.keys(summary.byCategory).length, 6);
  assert.ok(summary.gate.holdout.checks.length >= 6);
  assert.equal(usageCostMicro({ prompt_tokens: 1_000_000, completion_tokens: 0 }), 3_000_000);
});

// ─────────────────── 候选护栏的离线量化：为什么不启用 ───────────────────

test("字面护栏机制：忽略空白标点找公共子串；只降级无字面交集的 fits_category，其他关系不动", () => {
  assert.equal(hasSurfaceOverlap("今天整理了票据。", ["收一切报销、发票、票据相关。"]), true);
  assert.equal(hasSurfaceOverlap("“明天去 报销！”", ["记录已经完成的报销。"]), true, "排版差异不影响");
  assert.equal(hasSurfaceOverlap("楼下桂花开了", ["收一切报销、发票、票据相关。", "上个月报销了 300 块。"]), false);
  assert.equal(hasSurfaceOverlap("买。", ["买。"]), false, "不足两个字符不算交集");
  assert.equal(hasSurfaceOverlap("", ["任意"]), false);
  const request = RELATE();
  const decisions = [
    { candidateRef: "c1", relation: "fits_category", quote: "楼下桂花开了", rangeUTF16: [0, 6], representativeRef: "definition", representativeQuote: "收一切报销" },
    { candidateRef: "c2", relation: "same_thread", quote: "楼下桂花开了", rangeUTF16: [0, 6], representativeRef: "r2", representativeQuote: "上周跑步五公里", sharedSubject: "x" },
  ];
  const guarded = applySurfaceOverlapGuard(decisions, request);
  assert.deepEqual(guarded.decisions[0], { candidateRef: "c1", relation: "insufficient", quote: null, rangeUTF16: null });
  assert.deepEqual(guarded.decisions[1], decisions[1], "same_thread 即使无字面交集也不动");
  assert.deepEqual(guarded.downgrades, [{ candidateRef: "c1", requested: "fits_category", reason: "no_surface_overlap" }]);
  assert.deepEqual(decisions[0].relation, "fits_category", "不修改入参");
});

test("字面护栏离线量化（合成样例）：挡住的错误归属少于误伤的正确归属——结论是不启用", () => {
  const arms = [...ARMS, GUARDED_ARM];
  const clean = evaluateArms({ cases, arms });
  const noisy = evaluateArms({ cases, arms, relationErrorRate: 0.2, evidenceErrorRate: 0.2 });
  const span = noisy.span_ids.overall;
  const guarded = noisy[GUARDED_ARM].overall;
  // 判断全对时：护栏把本该归属的判成待定
  const falsePositive = clean.span_ids.overall.correctCommit - clean[GUARDED_ARM].overall.correctCommit;
  assert.ok(falsePositive >= 10, `判断全对时护栏误伤 ${falsePositive} 个正确归属`);
  // 判断有错时：挡住的错误归属 vs 又多误伤的正确归属
  const blockedWrong = (span.wrongEvidenceCommit + span.falseCommit) - (guarded.wrongEvidenceCommit + guarded.falseCommit);
  const lostCorrect = span.correctCommit - guarded.correctCommit;
  assert.ok(blockedWrong > 0 && blockedWrong < lostCorrect, `挡住 ${blockedWrong} 个错误归属，却多误伤 ${lostCorrect} 个正确归属`);
  // 「字面相关但意思相反」的证据一个都挡不住：重复文本与 Unicode 边界两类的证据无关归属原样保留
  for (const category of ["repeated_text", "unicode_boundary"]) {
    assert.equal(noisy[GUARDED_ARM].byCategory[category].wrongEvidenceCommit, noisy.span_ids.byCategory[category].wrongEvidenceCommit, category);
  }
  // 这正是任务书点名的情形：计划 ≠ 已完成，但两者用词相同，字面护栏无能为力
  const planCase = cases.find((c) => c.note === "计划不是已发生：字面命中但只是打算");
  assert.ok(planCase, "标注集里应有「计划不是事实」的样例");
  const request = validateRelateRequest(planCase.request);
  const wrong = planCase.labels.c1.forbiddenTargetSpans[0];
  const wrongSpan = buildEvidenceSpans(request).index.get(wrong);
  const wrongQuote = request.target.text.slice(wrongSpan.start, wrongSpan.end).trim();
  assert.equal(wrongQuote, "明天去报销。");
  assert.equal(hasSurfaceOverlap(wrongQuote, [request.candidates[0].definition, ...request.candidates[0].representatives.map((r) => r.text)]), true,
    "「明天去报销」与「报销记录」字面相交，护栏拦不住");
});
