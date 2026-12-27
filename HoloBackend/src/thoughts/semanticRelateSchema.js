import { GatewayError } from "../errors.js";
import { alignQuoteToSource } from "./quoteAlignment.js";
import { THOUGHT_REJECT_REASONS as R, rejectRequest, cleanIdViolation, boundedTextViolation, titleViolation } from "./requestRules.js";

/**
 * 想法语义关联 V3 /v1/thoughts/semantic-relate 输入/输出契约
 * （主方案 docs/thoughts/plans/2026-09-10-Holo想法本地语义图谱V3-完整实施方案-GLM.md §16.2）。
 *
 * 校验器是纯函数：只做结构、长度、枚举与逐字证据校验，不触碰网络与存储。
 * JS 字符串下标即 UTF-16 单位，与协议的 rangeUTF16 语义天然一致。
 * 请求校验的拒绝原因走 requestRules 的受控枚举（2026-12-19 B2），错误消息不再拼接 ref 值。
 */

export const RELATE_LIMITS = Object.freeze({
  requestBodyMaxBytes: 64 * 1024,
  targetTextMaxUTF16: 4_000,
  candidateMaxCount: 3,
  // schema 3（2026-10-12 主题双通道，A1 自查修复后全量核对）：脉络 ≤3 + 用户类别 ≤9
  candidateMaxCountV3: 12,
  titleMaxUTF16: 32,
  summaryMaxUTF16: 240,
  definitionMaxUTF16: 240,
  representativeMaxCount: 3,
  representativeTextMaxUTF16: 240,
  decisionsMaxCount: 12,
  quoteMaxUTF16: 120,
  idMaxUTF16: 64,
});

const RELATION_VALUES_V1 = Object.freeze(new Set(["same_thread", "related", "none", "insufficient"]));
// schema 3 新增 fits_category：符合用户类别定义（不要求共同对象，doc 双通道方案）
const RELATION_VALUES_V3 = Object.freeze(new Set(["same_thread", "fits_category", "related", "none", "insufficient"]));
// schema 4 新增 excludes_category：命中用户规则的明确排除（2026-11-16 类别规则层方案 §4 A2）
const RELATION_VALUES_V4 = Object.freeze(new Set(["same_thread", "fits_category", "excludes_category", "related", "none", "insufficient"]));
const CANDIDATE_KINDS = Object.freeze(new Set(["category", "thread"]));
const DEFINITION_SOURCES = Object.freeze(new Set(["user", "none"]));

/** 可缺省的正文类字段：出现且非 null 时才校验（长度、控制字符、非空白）。 */
function optionalTextViolation(value, maxLength, lengthReason) {
  if (value === undefined || value === null) return null;
  return boundedTextViolation(value, maxLength, lengthReason);
}

/** 短标识串的布尔形态：供模型输出校验（sharedSubject）使用，口径与请求侧一致。 */
function isCleanShortString(value, maxLength) {
  if (typeof value !== "string" || value.length === 0 || value.length > maxLength) return false;
  // eslint-disable-next-line no-control-regex
  return !/[\u0000-\u001f\u007f]/.test(value);
}

/** 正文类字符串的布尔形态：供 schema 4「definitionSource=user 必带 definition」使用，口径与请求侧一致。 */
function isBoundedText(value, maxLength) {
  if (typeof value !== "string" || value.length === 0 || value.length > maxLength) return false;
  // eslint-disable-next-line no-control-regex
  return !/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/.test(value);
}

/** 把共享规则得出的违规原因落成带字段路径的 400（只含枚举与固定文案）。 */
function fail(violation, field, message) {
  throw rejectRequest(violation.reason, field, message);
}

/**
 * 校验并归一化 /v1/thoughts/semantic-relate 请求体。
 * 返回 { schemaVersion, operationId, textRevision, engineVersion, target, candidates }；
 * 非法请求抛 4xx GatewayError。
 */
export function validateRelateRequest(body) {
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    throw rejectRequest(R.envelope, "body", "Request body must be an object");
  }
  if (![1, 2, 3, 4].includes(body.schemaVersion)) {
    throw rejectRequest(R.envelope, "schemaVersion", "schemaVersion must be 1, 2, 3 or 4");
  }
  const isV3 = body.schemaVersion >= 3;
  for (const [field, reason] of [["operationId", R.operationId], ["textRevision", R.revision], ["engineVersion", R.engineVersion]]) {
    const violation = cleanIdViolation(body[field], RELATE_LIMITS.idMaxUTF16, reason);
    if (violation) fail(violation, field, `${field} must be 1-64 clean chars`);
  }
  const target = body.target;
  if (!target || typeof target !== "object") {
    throw rejectRequest(R.fieldType, "target", "target must be an object");
  }
  const targetRefProblem = cleanIdViolation(target.ref, RELATE_LIMITS.idMaxUTF16, R.refInvalid);
  if (targetRefProblem) fail(targetRefProblem, "target.ref", "target.ref must be 1-64 clean chars");
  const targetTextProblem = boundedTextViolation(target.text, RELATE_LIMITS.targetTextMaxUTF16, R.targetTextLength);
  if (targetTextProblem) {
    fail(targetTextProblem, "target.text", `target.text must be 1-${RELATE_LIMITS.targetTextMaxUTF16} UTF-16 units`);
  }

  if (!Array.isArray(body.candidates)) {
    throw rejectRequest(R.fieldType, "candidates", "candidates must be a non-empty array");
  }
  if (body.candidates.length === 0) {
    throw rejectRequest(R.countOutOfRange, "candidates", "candidates must be a non-empty array");
  }
  const candidateCap = isV3 ? RELATE_LIMITS.candidateMaxCountV3 : RELATE_LIMITS.candidateMaxCount;
  if (body.candidates.length > candidateCap) {
    throw rejectRequest(R.countOutOfRange, "candidates", `candidates exceed ${candidateCap}`);
  }
  const allowedRefs = new Set([target.ref]);
  const candidates = body.candidates.map((candidate, index) => {
    if (!candidate || typeof candidate !== "object") {
      throw rejectRequest(R.fieldType, "candidates[]", `candidates[${index}] must be an object`);
    }
    const refProblem = cleanIdViolation(candidate.ref, RELATE_LIMITS.idMaxUTF16, R.refInvalid);
    if (refProblem) fail(refProblem, "candidates[].ref", `candidates[${index}].ref must be 1-64 clean chars`);
    if (allowedRefs.has(candidate.ref)) {
      // 不把 ref 值写进消息：ref 是想法/主题标识，属于用户内容标识
      throw rejectRequest(R.refDuplicate, "candidates[].ref", `candidates[${index}].ref duplicates the target or an earlier candidate`);
    }
    allowedRefs.add(candidate.ref);
    const titleProblem = titleViolation(candidate.title, RELATE_LIMITS.titleMaxUTF16);
    if (titleProblem) {
      fail(titleProblem, "candidates[].title", `candidates[${index}].title must be 1-${RELATE_LIMITS.titleMaxUTF16} UTF-16 units`);
    }
    const summaryProblem = optionalTextViolation(candidate.summary, RELATE_LIMITS.summaryMaxUTF16, R.summaryLength);
    if (summaryProblem) fail(summaryProblem, "candidates[].summary", `candidates[${index}].summary must be 1-${RELATE_LIMITS.summaryMaxUTF16} UTF-16 units`);
    // schema 3：kind 标通道（category=用户类别 / thread=内容脉络）；definition 只随类别候选
    if (candidate.kind !== undefined && candidate.kind !== null && !CANDIDATE_KINDS.has(candidate.kind)) {
      throw rejectRequest(R.kindInvalid, "candidates[].kind", `candidates[${index}].kind must be category or thread`);
    }
    const definitionProblem = optionalTextViolation(candidate.definition, RELATE_LIMITS.definitionMaxUTF16, R.definitionLength);
    if (definitionProblem) {
      fail(definitionProblem, "candidates[].definition", `candidates[${index}].definition must be 1-${RELATE_LIMITS.definitionMaxUTF16} UTF-16 units`);
    }
    // schema 4（2026-11-16 类别规则层）：kind 与 definitionSource 必填，definition 只随用户规则。
    // 缺字段/类型错位一律按协议错误拒绝（方案 §4 A2：不生成空结果回执）。
    if (body.schemaVersion === 4) {
      if (candidate.kind === undefined || candidate.kind === null || !CANDIDATE_KINDS.has(candidate.kind)) {
        throw rejectRequest(R.kindInvalid, "candidates[].kind", `candidates[${index}].kind must be category or thread`);
      }
      if (!DEFINITION_SOURCES.has(candidate.definitionSource)) {
        throw rejectRequest(R.definitionSourceInvalid, "candidates[].definitionSource",
          `candidates[${index}].definitionSource must be user or none`);
      }
      if (candidate.kind === "thread" && candidate.definitionSource !== "none") {
        throw rejectRequest(R.relationCrossField, "candidates[].definitionSource",
          `candidates[${index}].definitionSource must be none for thread candidates`);
      }
      if (candidate.definitionSource === "user") {
        if (!isBoundedText(candidate.definition, RELATE_LIMITS.definitionMaxUTF16)) {
          throw rejectRequest(R.relationCrossField, "candidates[].definition",
            `candidates[${index}].definition must be 1-${RELATE_LIMITS.definitionMaxUTF16} UTF-16 units when definitionSource is user`);
        }
      } else if (candidate.definition !== undefined && candidate.definition !== null) {
        throw rejectRequest(R.relationCrossField, "candidates[].definition",
          `candidates[${index}].definition must be null when definitionSource is none`);
      }
    }
    if (!Array.isArray(candidate.representatives)) {
      throw rejectRequest(R.fieldType, "candidates[].representatives", `candidates[${index}].representatives must be non-empty`);
    }
    if (candidate.representatives.length === 0 && body.schemaVersion === 1) {
      throw rejectRequest(R.countOutOfRange, "candidates[].representatives", `candidates[${index}].representatives must be non-empty`);
    }
    if (candidate.representatives.length > RELATE_LIMITS.representativeMaxCount) {
      throw rejectRequest(R.countOutOfRange, "candidates[].representatives",
        `candidates[${index}].representatives exceed ${RELATE_LIMITS.representativeMaxCount}`);
    }
    const representatives = candidate.representatives.map((rep, rIndex) => {
      if (!rep || typeof rep !== "object") {
        throw rejectRequest(R.fieldType, "candidates[].representatives[]", `candidates[${index}].representatives[${rIndex}] must be an object`);
      }
      const repRefProblem = cleanIdViolation(rep.ref, RELATE_LIMITS.idMaxUTF16, R.refInvalid);
      if (repRefProblem) {
        fail(repRefProblem, "candidates[].representatives[].ref", `candidates[${index}].representatives[${rIndex}].ref invalid`);
      }
      const repTextProblem = boundedTextViolation(rep.text, RELATE_LIMITS.representativeTextMaxUTF16, R.representativeTextLength);
      if (repTextProblem) {
        fail(repTextProblem, "candidates[].representatives[].text",
          `candidates[${index}].representatives[${rIndex}].text must be 1-${RELATE_LIMITS.representativeTextMaxUTF16} UTF-16 units`);
      }
      return { ref: rep.ref, text: rep.text };
    });
    const normalized = {
      ref: candidate.ref,
      title: candidate.title,
      summary: candidate.summary ?? null,
      kind: candidate.kind ?? null,
      definition: candidate.definition ?? null,
      representatives,
    };
    // definitionSource 只在 schema 4 的归一化产物上出现：schema 1/2/3 的模型入参
    // JSON 逐字节保持原样（行为零变化的硬约束）。
    if (body.schemaVersion === 4) normalized.definitionSource = candidate.definitionSource;
    // schema 4 类别候选不传 AI 主题摘要作为默认证据（2026-11-16 方案 A1.4/§4 表格）：
    // brief summary 一律剥离，类别判据只剩用户定义（user 档）或标题+合规纳入例（none 档），
    // 模型入参与证据回源两侧同时生效。schema 1/2/3 与 schema 4 的 thread 候选不受影响。
    if (body.schemaVersion === 4 && normalized.kind === "category") normalized.summary = null;
    return normalized;
  });

  return {
    schemaVersion: body.schemaVersion,
    operationId: body.operationId,
    textRevision: body.textRevision,
    engineVersion: body.engineVersion,
    target: { ref: target.ref, text: target.text },
    candidates,
  };
}

/**
 * 校验模型输出（已在调用方解析为对象）。
 * 规则（方案 §16.2/§10.1）：
 * - decisions 只允许请求中的 candidateRef（拒绝模型自造 Topic）；
 * - relation 只允许 same_thread/related/none/insufficient；
 * - quote 必须是目标正文逐字片段且 rangeUTF16 与之一致；
 * - 任何 decision 出现数值 confidence 即整体 malformed；
 * - decisions 缺失视为 insufficient 空结果（允许空）。
 * schema 3 追加 fits_category；schema 4（2026-11-16 类别规则层方案 §4 A2）追加
 * excludes_category，并按候选 kind/definitionSource 施加交叉约束：
 * 类别禁 same_thread、脉络禁 fits_category/excludes_category、排除须 category+user
 * 且四件证据齐备（缺一即协议错误，不降级 insufficient）。
 * 返回 { decisions } 或 { malformed, reason }。
 */
export function validateRelateModelOutput(output, parsedRequest) {
  if (!output || typeof output !== "object") return { malformed: true, reason: "not_object" };
  const isV3 = parsedRequest.schemaVersion >= 3;
  const isV4 = parsedRequest.schemaVersion === 4;
  const relationValues = isV4 ? RELATION_VALUES_V4 : isV3 ? RELATION_VALUES_V3 : RELATION_VALUES_V1;
  const allowedRefs = new Set(parsedRequest.candidates.map((c) => c.ref));
  const decisionsRaw = output.decisions;
  if (decisionsRaw === undefined || decisionsRaw === null) {
    if (parsedRequest.schemaVersion >= 2) return { malformed: true, reason: "decisions_missing" };
    return { decisions: [] };
  }
  if (!Array.isArray(decisionsRaw) || decisionsRaw.length > RELATE_LIMITS.decisionsMaxCount) {
    return { malformed: true, reason: "decisions_shape" };
  }
  // schema ≥ 2：decisions 为空数组（但候选非空）仍整批拒绝，防止模型完全答非所问被静默吞成全 insufficient；
  // 若返回了非空子集且其余条均合法，则在循环后按输入顺序将漏掉的少数候选补齐为 insufficient（不连累已合法候选）。
  if (parsedRequest.schemaVersion >= 2 && decisionsRaw.length === 0) {
    return { malformed: true, reason: "decisions_missing" };
  }
  const seen = new Set();
  const decisions = [];
  const downgrades = { quoteNotVerbatim: 0, missingDecisions: 0 };
  for (const item of decisionsRaw) {
    if (!item || typeof item !== "object") return { malformed: true, reason: "decision_not_object" };
    if (typeof item.candidateRef !== "string" || !allowedRefs.has(item.candidateRef)) {
      return { malformed: true, reason: "candidate_ref_not_allowed" };
    }
    if (seen.has(item.candidateRef)) return { malformed: true, reason: "candidate_ref_duplicated" };
    seen.add(item.candidateRef);
    if (!relationValues.has(item.relation)) {
      return { malformed: true, reason: "relation_enum" };
    }
    // schema 4（类别规则层）：关系与候选通道/规则来源的交叉约束（方案 §4 A2）。
    // 类别禁 same_thread；内容脉络禁 fits_category/excludes_category；
    // excludes_category 只允许 category + definitionSource=user 组合。
    if (isV4) {
      const refCandidate = parsedRequest.candidates.find((c) => c.ref === item.candidateRef);
      if ((refCandidate.kind === "category" && item.relation === "same_thread")
          || (refCandidate.kind === "thread"
              && (item.relation === "fits_category" || item.relation === "excludes_category"))) {
        return { malformed: true, reason: "relation_cross_kind" };
      }
      if (item.relation === "excludes_category" && refCandidate.definitionSource !== "user") {
        return { malformed: true, reason: "excludes_category_requires_user_rule" };
      }
    }
    if (item.confidence !== undefined && item.confidence !== null) {
      return { malformed: true, reason: "confidence_forbidden" };
    }
    if (item.relation === "none" || item.relation === "insufficient"
        || (parsedRequest.schemaVersion >= 2 && item.relation === "related")) {
      decisions.push({ candidateRef: item.candidateRef, relation: item.relation, quote: null, rangeUTF16: null });
      continue;
    }
    // schema ≥ 2 的正向归属（same_thread / fits_category）若模型未给出 quote（undefined / null / ""）：
    // 与主题侧依据缺失同口径，仅将该候选降为 insufficient，不写归属、不连累同批其余候选整批 502。
    // schema 4 的 excludes_category 与 schema 1 维持严格整批拒绝契约。
    if (parsedRequest.schemaVersion >= 2
        && (item.relation === "same_thread" || item.relation === "fits_category")
        && (item.quote === undefined || item.quote === null || item.quote === "")) {
      decisions.push({ candidateRef: item.candidateRef, relation: "insufficient", quote: null, rangeUTF16: null });
      continue;
    }
    // 正式归属（same_thread / fits_category / excludes_category）必须携带可核对证据；V1 的 related 保留原契约。
    if (typeof item.quote !== "string" || item.quote.length === 0
        || (parsedRequest.schemaVersion === 1 && item.quote.length > RELATE_LIMITS.quoteMaxUTF16)) {
      return { malformed: true, reason: "quote_shape" };
    }
    const text = parsedRequest.target.text;
    // 证据回源契约不变；排版微差（空白/大小写/引号形态/全半角标点/首尾包裹）由服务端对齐（quoteAlignment.js）。
    // schema ≥ 2 的正向归属（same_thread / fits_category）若目标侧引文无法回源：
    // 与「缺 quote」「主题侧依据无法回源」统一口径，仅将该候选降为 insufficient，
    // 不写归属、不连累同批其余候选整批 502（2026-12-27 根治）。
    // schema 4 的 excludes_category（可撤销既有归属）与 schema 1 维持严格整批拒绝契约。
    let quote = alignQuoteToSource(item.quote, text);
    if (!quote) {
      if (parsedRequest.schemaVersion >= 2
          && (item.relation === "same_thread" || item.relation === "fits_category")) {
        downgrades.quoteNotVerbatim += 1;
        decisions.push({ candidateRef: item.candidateRef, relation: "insufficient", quote: null, rangeUTF16: null });
        continue;
      }
      return { malformed: true, reason: "quote_not_verbatim" };
    }
    const start = text.indexOf(quote);
    // 先核对完整引用确实来自原文，再规范成协议允许的证据长度；不信任部分匹配。
    // 模型经常复制整段，长度属于传输规范，不应使已核对的笔记无限重试。
    if (parsedRequest.schemaVersion >= 2 && quote.length > RELATE_LIMITS.quoteMaxUTF16) {
      quote = quote.slice(0, RELATE_LIMITS.quoteMaxUTF16);
      if (/[\uD800-\uDBFF]$/.test(quote)) quote = quote.slice(0, -1);
    }
    const range = parsedRequest.schemaVersion >= 2 ? [start, start + quote.length] : item.rangeUTF16;
    if (!Array.isArray(range) || range.length !== 2
        || !Number.isInteger(range[0]) || !Number.isInteger(range[1])
        || range[0] !== start || range[1] !== start + quote.length) {
      return { malformed: true, reason: "range_mismatch" };
    }
    let evidence = {};
    if (parsedRequest.schemaVersion >= 2 && (item.relation === "same_thread" || item.relation === "fits_category")) {
      const candidate = parsedRequest.candidates.find(c => c.ref === item.candidateRef);
      // schema 3 起类别定义是独立字段（与 AI 摘要 summary 分开）；"definition" 依据
      // 的回源基准=类别定义优先，其次摘要，最后标题。
      // schema 4 类别候选（2026-11-16 方案 A1.4 收紧）一律不把 brief summary 当证据回源：
      // user 档只回源用户定义，none 档只回源标题（合规纳入例走 representatives 各自文本）。
      const definitionBasis = isV4 && candidate.kind === "category"
        ? (candidate.definitionSource === "user" ? candidate.definition : candidate.title)
        : isV3
          ? (candidate.definition ?? candidate.summary ?? candidate.title)
          : (candidate.summary ?? candidate.title);
      const basis = item.representativeRef === "definition"
        ? definitionBasis
        : candidate.representatives.find(r => r.ref === item.representativeRef)?.text;
      // 主题侧依据同样走对齐：排版微差不判依据不足（quoteAlignment.js，2026-10-19）。
      const representativeAligned = (typeof item.representativeQuote === "string" && item.representativeQuote.length)
        ? alignQuoteToSource(item.representativeQuote, basis ?? "")
        : null;
      if (!representativeAligned) {
        // 这个候选缺少可核对的主题侧依据：明确保留为依据不足，不写归属，也不阻塞其他候选。
        decisions.push({ candidateRef: item.candidateRef, relation: "insufficient", quote: null, rangeUTF16: null });
        continue;
      }
      // fits_category 是类别符合（无「共同对象」语义），sharedSubject 仅 same_thread 必填。
      if (item.relation === "same_thread" && !isCleanShortString(item.sharedSubject, 120)) {
        return { malformed: true, reason: "shared_subject_missing" };
      }
      let representativeQuote = representativeAligned.slice(0, 120);
      if (/[\uD800-\uDBFF]$/.test(representativeQuote)) representativeQuote = representativeQuote.slice(0, -1);
      evidence = item.relation === "same_thread"
        ? { representativeRef: item.representativeRef, representativeQuote, sharedSubject: item.sharedSubject }
        : { representativeRef: item.representativeRef, representativeQuote };
    } else if (item.relation === "excludes_category") {
      // schema 4 类别排除是可撤销既有 AI 归属的负向决定（方案 §4 A2）：必须同时携带
      // 目标 quote/rangeUTF16（上方已核对）与规则侧证据——representativeRef 恒为
      // "definition"，representativeQuote 从用户规则原文逐字引用明确排除的那一句/短语。
      // 任一证据缺失或不可逐字回源即协议错误整批拒绝，不降级、不生成空结果回执。
      const candidate = parsedRequest.candidates.find((c) => c.ref === item.candidateRef);
      const aligned = (typeof item.representativeQuote === "string" && item.representativeQuote.length > 0)
        ? alignQuoteToSource(item.representativeQuote, candidate.definition)
        : null;
      if (item.representativeRef !== "definition" || !aligned) {
        return { malformed: true, reason: "excludes_category_evidence_incomplete" };
      }
      let representativeQuote = aligned.slice(0, RELATE_LIMITS.quoteMaxUTF16);
      if (/[\uD800-\uDBFF]$/.test(representativeQuote)) representativeQuote = representativeQuote.slice(0, -1);
      evidence = { representativeRef: "definition", representativeQuote };
    }
    decisions.push({ candidateRef: item.candidateRef, relation: item.relation, quote, rangeUTF16: [range[0], range[1]], ...evidence });
  }
  // schema ≥ 2：长上下文下模型偶发漏掉 1–2 个 candidateRef，将缺失候选补齐为 insufficient（保守不归属），
  // 保持 decisions 长度与候选数一致，满足客户端契约；同时记录 missingDecisions 供观测。
  if (parsedRequest.schemaVersion >= 2 && decisions.length < parsedRequest.candidates.length) {
    for (const candidate of parsedRequest.candidates) {
      if (!seen.has(candidate.ref)) {
        seen.add(candidate.ref);
        downgrades.missingDecisions += 1;
        decisions.push({ candidateRef: candidate.ref, relation: "insufficient", quote: null, rangeUTF16: null });
      }
    }
  }
  return { decisions, downgrades };
}
