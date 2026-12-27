import { validateRelateModelOutput } from "./semanticRelateSchema.js";

/**
 * 证据编号（C2 试验，2026-12-19）——让模型「选编号」而不是「抄原文」。
 *
 * 现状：模型必须从目标正文逐字抄出 quote，服务端再对齐回原文。2026-12-19 用合成文本实测：
 * 模型只要给引用加上引号包裹、首尾省略号，或把句号写成半角点，对齐即失败、整批 502，
 * 钱已花却没有可落库的结果。这些是「抄写包装」错误，证据本身是真的。
 *
 * 本模块把请求里允许使用的原文切成连续片段并编号（目标侧 T1…Tn；候选 k 的代表条目 j
 * 的句片 R{k}.{j}.{i}；候选 k 的定义/依据句片 D{k}.{i}），模型只报编号，原文与 UTF-16
 * 范围全部由服务端回填。抄写环节消失，这类失败从机制上不再发生。
 *
 * 纪律：
 * - 编号只在当前请求内有效，按请求顺序确定性生成；原文不落日志。
 * - 回填后仍交给现有 validateRelateModelOutput 做最终把关：枚举、候选范围、交叉约束、
 *   sharedSubject 等契约一条不少——不降低既有证据标准。
 * - 编号无效不纠猜、不伪造：该候选降为 insufficient（待定、不归属），其他候选不受影响。
 *   v4 的 excludes_category 证据缺失仍按既有契约整批拒绝（方案 §4 A2 明文不降级）。
 * - 编号正确不等于语义正确：选了真实但无关的片段，服务端无法用规则识别，
 *   只能靠对照评测的「错误强归属率」把关（见 tests/fixtures/thoughtSpanEval.js）。
 *
 * 本模块是纯函数，不被任何运行路径引用；接入由服务端开关控制，默认关闭。
 */

/** 单个证据片段的 UTF-16 上限（与协议 quoteMaxUTF16 一致；超长片段按安全边界再切）。 */
export const EVIDENCE_SPAN_MAX_UTF16 = 120;
/** 试验版本：进重放键命名空间与证据冷却指纹，与旧路径结果互不命中。 */
export const EVIDENCE_SPAN_VERSION = "span_ids_v1";

// 句子终止标点；换行同样是边界
const SENTENCE_TERMINATORS = new Set(["。", "！", "？", "!", "?", "；", ";", "\n", "\r"]);
// 超长片段再切时的次级边界（由松到紧）
const SOFT_BREAKS = [/[，,、]/, /[ \t]/];

/**
 * 在 UTF-16 安全边界（不切断代理对）处切，返回相对切片起点的偏移。
 * 片段首个字素簇本身是代理对而上限不足 2 时，整簇保留——否则无处分切，
 * 循环无法前进（协议上限 120，线上遇不到；纯函数对任意输入都必须收敛）。
 */
function safeCut(text, ideal) {
  let cut = Math.min(ideal, text.length);
  // 不把切断位置留在代理对中间
  if (cut > 0 && cut < text.length && /[\uD800-\uDBFF]/.test(text.charAt(cut - 1))) cut -= 1;
  if (cut === 0) {
    cut = /[\uD800-\uDBFF]/.test(text.charAt(0)) && /[\uDC00-\uDFFF]/.test(text.charAt(1)) ? 2 : 1;
  }
  return cut;
}

/** 找 [start, hardEnd) 内最后一个次级边界之后的 position；找不到返回 -1。 */
function lastSoftBreak(text, start, hardEnd) {
  for (const pattern of SOFT_BREAKS) {
    for (let i = hardEnd - 1; i > start; i--) {
      if (pattern.test(text.charAt(i))) return i + 1;
    }
  }
  return -1;
}

/**
 * 把正文切成连续片段：优先句界（终止标点/换行），超长片段按逗号、空格再切，
 * 仍超长则按 UTF-16 安全边界硬切。片段连续覆盖 [0, text.length)，无重叠无空洞；
 * 句末标点之后的空白与换行归入前一片段尾部。
 * 返回 [{ start, end }]（UTF-16 半开区间）。
 */
export function splitIntoSpans(text, maxUTF16 = EVIDENCE_SPAN_MAX_UTF16) {
  const bounds = [];
  let start = 0;
  let i = 0;
  while (i < text.length) {
    if (SENTENCE_TERMINATORS.has(text.charAt(i))) {
      let end = i + 1;
      // 吸收紧随的空白与换行（含连续终止标点，如「？！」）
      while (end < text.length && (/\s/.test(text.charAt(end)) || SENTENCE_TERMINATORS.has(text.charAt(end)))) end++;
      bounds.push([start, end]);
      start = end;
      i = end;
      continue;
    }
    i++;
  }
  if (start < text.length) bounds.push([start, text.length]);
  // 超长片段再切
  const result = [];
  for (const [from, to] of bounds) {
    let s = from;
    while (to - s > maxUTF16) {
      const hardEnd = Math.min(to, s + safeCut(text.slice(s, to), maxUTF16));
      const soft = lastSoftBreak(text, s, hardEnd);
      const cut = soft > s ? soft : hardEnd;
      result.push([s, cut]);
      s = cut;
    }
    if (to > s) result.push([s, to]);
  }
  return result;
}

/** 依据文本的选取与现有校验器 definitionBasis 完全一致。 */
function definitionBasisOf(candidate, schemaVersion) {
  if (schemaVersion === 4 && candidate.kind === "category") {
    return { text: candidate.definitionSource === "user" ? candidate.definition : candidate.title,
      source: candidate.definitionSource === "user" ? "definition" : "title" };
  }
  if (schemaVersion >= 3) {
    if (candidate.definition) return { text: candidate.definition, source: "definition" };
    if (candidate.summary) return { text: candidate.summary, source: "summary" };
    return { text: candidate.title, source: "title" };
  }
  if (candidate.summary) return { text: candidate.summary, source: "summary" };
  return { text: candidate.title, source: "title" };
}

const makeId = (kind, ...parts) => `${kind}${parts.join(".")}`;

/**
 * 构建当前请求的证据编号表。
 * 返回 { target, candidates, index }；index 是编号 → 片段的映射（含来源与归属，供回填校验）。
 */
export function buildEvidenceSpans(parsedRequest) {
  const targetText = parsedRequest.target.text;
  const target = splitIntoSpans(targetText).map(([start, end], i) => ({ id: makeId("T", i + 1), start, end }));
  const index = new Map();
  target.forEach((span) => index.set(span.id, { ...span, side: "target", text: targetText }));

  const candidates = parsedRequest.candidates.map((candidate, k) => {
    const basis = definitionBasisOf(candidate, parsedRequest.schemaVersion);
    const definition = (basis.text ? splitIntoSpans(basis.text) : []).map(([start, end], i) => ({
      id: makeId("D", k + 1, i + 1), start, end,
    }));
    definition.forEach((span) => index.set(span.id, {
      ...span, side: "definition", candidateRef: candidate.ref, text: basis.text, basisSource: basis.source,
    }));
    const representatives = candidate.representatives.map((rep, j) => {
      const spans = splitIntoSpans(rep.text).map(([start, end], i) => ({ id: makeId("R", k + 1, j + 1, i + 1), start, end }));
      spans.forEach((span) => index.set(span.id, {
        ...span, side: "representative", candidateRef: candidate.ref, representativeRef: rep.ref, text: rep.text,
      }));
      return { ref: rep.ref, spans };
    });
    return { ref: candidate.ref, basisSource: basis.source, definition, representatives };
  });

  return { target, candidates, index };
}

/** 给模型的用户消息：原文只出现一次，按片段列出并带编号。 */
export function buildSpanUserContent(parsedRequest, spans) {
  const text = (span, source) => source.slice(span.start, span.end);
  return JSON.stringify({
    schemaVersion: parsedRequest.schemaVersion,
    evidenceStyle: EVIDENCE_SPAN_VERSION,
    target: {
      ref: parsedRequest.target.ref,
      spans: spans.target.map((span) => ({ id: span.id, text: text(span, parsedRequest.target.text) })),
    },
    candidates: parsedRequest.candidates.map((candidate, k) => {
      const built = spans.candidates[k];
      const basisText = built.definition.length ? spans.index.get(built.definition[0].id).text : "";
      return {
        ref: candidate.ref,
        title: candidate.title,
        kind: candidate.kind ?? null,
        definitionSource: candidate.definitionSource ?? null,
        definitionSpans: built.definition.map((span) => ({ id: span.id, text: text(span, basisText) })),
        representatives: built.representatives.map((rep, j) => ({
          ref: rep.ref,
          spans: rep.spans.map((span) => ({ id: span.id, text: text(span, candidate.representatives[j].text) })),
        })),
      };
    }),
  });
}

/** 降级原因（封闭枚举，只进日志）。 */
export const EVIDENCE_SPAN_DOWNGRADE_REASONS = Object.freeze({
  targetSpanMissing: "target_span_missing",
  targetSpanInvalid: "target_span_invalid",
  representativeSpanMissing: "representative_span_missing",
  representativeSpanInvalid: "representative_span_invalid",
  representativeSpanEmpty: "representative_span_empty",
});

const COMMITTING_RELATIONS = new Set(["same_thread", "fits_category", "excludes_category"]);

/** 片段原文裁掉首尾空白后的精确子串；裁完为空返回 null。 */
function evidenceTextOf(span) {
  const raw = span.text.slice(span.start, span.end);
  const trimmed = raw.trim();
  if (!trimmed) return null;
  let quote = trimmed.length > EVIDENCE_SPAN_MAX_UTF16
    ? trimmed.slice(0, EVIDENCE_SPAN_MAX_UTF16) : trimmed;
  if (/[\uD800-\uDBFF]$/.test(quote)) quote = quote.slice(0, -1);
  return { quote };
}

/**
 * 校验试验版模型输出并回填成现有 decisions 形状。
 * 输入每条 decision：{ candidateRef, relation, evidenceSpan, representativeSpan, sharedSubject }。
 * 返回 { decisions, downgrades } 或 { malformed, reason }。
 *
 * 降级规则（编号无效 → 该候选 insufficient，不纠猜不归属，其他候选不受影响）：
 *   只作用于归属类关系的目标侧/主题侧证据。以下情形维持既有契约整批拒绝：
 *   v4 excludes_category 证据缺失、结构错误（候选范围/枚举/数量/交叉约束/confidence/sharedSubject）。
 */
export function validateSpanModelOutput(output, parsedRequest, spans = buildEvidenceSpans(parsedRequest)) {
  if (!output || typeof output !== "object") return { malformed: true, reason: "not_object" };
  const decisionsRaw = output.decisions;
  if (!Array.isArray(decisionsRaw)) return { malformed: true, reason: "decisions_shape" };
  if (parsedRequest.schemaVersion >= 2 && decisionsRaw.length !== parsedRequest.candidates.length) {
    return { malformed: true, reason: "decisions_missing" };
  }

  const candidateIndex = new Map(parsedRequest.candidates.map((c, i) => [c.ref, i]));
  const isV1 = parsedRequest.schemaVersion === 1;
  const downgrades = [];
  const filled = [];

  for (const item of decisionsRaw) {
    if (!item || typeof item !== "object") return { malformed: true, reason: "decision_not_object" };
    if (item.confidence !== undefined && item.confidence !== null) return { malformed: true, reason: "confidence_forbidden" };
    const index = candidateIndex.get(item.candidateRef);
    if (index === undefined) return { malformed: true, reason: "candidate_ref_not_allowed" };

    const relation = item.relation;
    const committing = COMMITTING_RELATIONS.has(relation);
    // v1 的 related 保留原契约：需要目标侧引用，不需要主题侧
    const needsTarget = committing || (isV1 && relation === "related");
    if (!needsTarget) {
      filled.push({ candidateRef: item.candidateRef, relation, quote: null, rangeUTF16: null });
      continue;
    }

    // 目标侧证据：必须是目标片段编号
    const targetSpan = spans.index.get(item.evidenceSpan);
    const targetEvidence = targetSpan?.side === "target" ? evidenceTextOf(targetSpan) : null;
    // 主题侧证据：必须属于本候选
    const repSpan = spans.index.get(item.representativeSpan);
    const repBelongs = Boolean(repSpan && repSpan.candidateRef === item.candidateRef
      && (repSpan.side === "definition" || repSpan.side === "representative"));
    const repEvidence = committing && repBelongs ? evidenceTextOf(repSpan) : null;
    const definitionOnly = relation === "excludes_category";
    const repValid = !committing || (repEvidence !== null && (!definitionOnly || repSpan.side === "definition"));

    if (!targetEvidence || !repValid) {
      // v4 排除关系证据缺失：既有契约明文「缺一即协议错误，不降级」
      if (definitionOnly) return { malformed: true, reason: "excludes_category_evidence_incomplete" };
      downgrades.push({
        candidateRef: item.candidateRef,
        requested: relation,
        reason: !targetEvidence
          ? (item.evidenceSpan == null ? EVIDENCE_SPAN_DOWNGRADE_REASONS.targetSpanMissing : EVIDENCE_SPAN_DOWNGRADE_REASONS.targetSpanInvalid)
          : (item.representativeSpan == null ? EVIDENCE_SPAN_DOWNGRADE_REASONS.representativeSpanMissing : EVIDENCE_SPAN_DOWNGRADE_REASONS.representativeSpanInvalid),
      });
      filled.push({ candidateRef: item.candidateRef, relation: "insufficient", quote: null, rangeUTF16: null });
      continue;
    }

    // 目标侧回填：rangeUTF16 取首次出现位置，与现有校验器 text.indexOf(quote) 的口径一致
    // （相同原文重复出现时，证据文本相同，不存在「回填成另一段文字」的歧义）
    const start = parsedRequest.target.text.indexOf(targetEvidence.quote);
    const filledItem = {
      candidateRef: item.candidateRef,
      relation,
      quote: targetEvidence.quote,
      rangeUTF16: [start, start + targetEvidence.quote.length],
    };
    if (committing) {
      // 主题侧回填：定义句片 → representativeRef "definition"；代表句片 → 该条目 ref
      Object.assign(filledItem, repSpan.side === "definition"
        ? { representativeRef: "definition", representativeQuote: repEvidence.quote }
        : { representativeRef: repSpan.representativeRef, representativeQuote: repEvidence.quote });
      if (relation === "same_thread") filledItem.sharedSubject = item.sharedSubject;
    }
    filled.push(filledItem);
  }

  // 最终把关：复用现有契约校验（枚举、交叉约束、逐字回源、sharedSubject、数量一致）
  const checked = validateRelateModelOutput({ decisions: filled }, parsedRequest);
  if (checked.malformed) return checked;
  return { decisions: checked.decisions, downgrades };
}

// ───────────────────────── 候选护栏（离线评估用，默认不启用） ─────────────────────────

/** 去掉空白与标点，只留可用于字面比较的字符。 */
function comparableChars(text) {
  return [...String(text ?? "")].filter((ch) => !/[\s\p{P}\p{S}]/u.test(ch));
}

/**
 * 目标证据与候选依据之间是否存在长度 ≥ minShared 的公共子串（按字符，忽略空白与标点）。
 * 只用于 fits_category 的「完全不跑题」检查：类别符合通常有共同的词（报销、会议、跑步）。
 */
export function hasSurfaceOverlap(targetQuote, basisTexts, minShared = 2) {
  const target = comparableChars(targetQuote).join("");
  if (target.length < minShared) return false;
  const bases = basisTexts.map((text) => comparableChars(text).join(""));
  for (let start = 0; start + minShared <= target.length; start++) {
    for (let length = Math.min(target.length - start, 12); length >= minShared; length--) {
      const piece = target.slice(start, start + length);
      if (bases.some((basis) => basis.includes(piece))) return true;
    }
  }
  return false;
}

/**
 * 字面护栏：对 fits_category 的归属，目标证据与该候选的依据（定义或标题 + 代表笔记）完全没有
 * 字面交集时，建议降为待定。**默认不启用**——离线对照（tests/thought-evidence-spans.test.js）
 * 显示它只能挡住「完全跑题」的证据，挡不住「字面相关但语义相反」的证据（计划 vs 已完成、否定）。
 * 同一候选的其他关系不动：same_thread 允许无字面重叠的延续，excludes_category 引用的是规则排除句。
 * 返回 { decisions, downgraded } 的新对象，不修改入参。
 */
export function applySurfaceOverlapGuard(decisions, parsedRequest, downgrades = []) {
  const kept = [];
  const added = [...downgrades];
  for (const decision of decisions) {
    if (decision.relation === "fits_category" && decision.quote) {
      const candidate = parsedRequest.candidates.find((c) => c.ref === decision.candidateRef);
      const basisTexts = candidate.kind === "category" && parsedRequest.schemaVersion === 4 && candidate.definitionSource === "none"
        ? [candidate.title, ...candidate.representatives.map((r) => r.text)]
        : [candidate.definition ?? candidate.summary ?? candidate.title, ...candidate.representatives.map((r) => r.text)];
      if (!hasSurfaceOverlap(decision.quote, basisTexts)) {
        kept.push({ candidateRef: decision.candidateRef, relation: "insufficient", quote: null, rangeUTF16: null });
        added.push({ candidateRef: decision.candidateRef, requested: "fits_category", reason: "no_surface_overlap" });
        continue;
      }
    }
    kept.push(decision);
  }
  return { decisions: kept, downgrades: added };
}
