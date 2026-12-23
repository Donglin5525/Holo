import { GatewayError } from "../errors.js";
import { alignQuoteToSource } from "./quoteAlignment.js";
import { THOUGHT_REJECT_REASONS as R, rejectRequest, cleanIdViolation, boundedTextViolation, titleViolation } from "./requestRules.js";

/**
 * 归档类别理解器 /v1/thoughts/category-brief 输入/输出契约
 * （2026-10-12 主题双通道·零打扰：AI 代写/精化 classification 主题的「收什么」定义）。
 *
 * 校验器是纯函数：结构、长度、枚举与逐字证据校验，不触网络与存储。
 * 与 relate 同纪律：成员片段是用户笔记正文，purpose 一律 metadata_only。
 * 请求校验的拒绝原因走 requestRules 的受控枚举（2026-12-19 B2），错误消息不再拼接 ref 值。
 */

export const BRIEF_LIMITS = Object.freeze({
  requestBodyMaxBytes: 64 * 1024,
  titleMaxUTF16: 32,
  userDefinitionMaxUTF16: 240,
  briefDefinitionMaxUTF16: 240,
  exclusionMaxUTF16: 40,
  exclusionMaxCount: 6,
  memberMaxCount: 10,
  memberMinCount: 3,
  removalMaxCount: 3,
  memberTextMaxUTF16: 240,
  quoteMaxUTF16: 80,
  evidenceMaxCount: 4,
  idMaxUTF16: 64,
});

const MEMBER_SOURCES = Object.freeze(new Set(["user", "ai", "legacy"]));

/** 输出校验仍用布尔形态的正文规则：长度与控制字符口径与请求侧一致，但不要求非空白。 */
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
 * 校验并归一化请求体。返回
 * { schemaVersion, operationId, engineVersion, topic: {title, userDefinition, currentBrief},
 *   members: [{ref, text, source}], removals: [{ref, text}] }。
 */
export function validateBriefRequest(body) {
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    throw rejectRequest(R.envelope, "body", "Request body must be an object");
  }
  if (body.schemaVersion !== 1) {
    throw rejectRequest(R.envelope, "schemaVersion", "schemaVersion must be 1");
  }
  for (const [field, reason] of [["operationId", R.operationId], ["engineVersion", R.engineVersion]]) {
    const violation = cleanIdViolation(body[field], BRIEF_LIMITS.idMaxUTF16, reason);
    if (violation) fail(violation, field, `${field} must be 1-64 clean chars`);
  }
  const topic = body.topic;
  if (!topic || typeof topic !== "object") {
    throw rejectRequest(R.fieldType, "topic", "topic must be an object");
  }
  const titleProblem = titleViolation(topic.title, BRIEF_LIMITS.titleMaxUTF16);
  if (titleProblem) fail(titleProblem, "topic.title", `topic.title must be 1-${BRIEF_LIMITS.titleMaxUTF16} UTF-16 units`);
  for (const field of ["userDefinition", "currentBrief"]) {
    if (topic[field] === undefined || topic[field] === null) continue;
    const violation = boundedTextViolation(topic[field], BRIEF_LIMITS.userDefinitionMaxUTF16, R.definitionLength);
    if (violation) fail(violation, `topic.${field}`, `topic.${field} must be 1-${BRIEF_LIMITS.userDefinitionMaxUTF16} UTF-16 units`);
  }
  if (!Array.isArray(body.members)) {
    throw rejectRequest(R.fieldType, "members", "members must be an array");
  }
  if (body.members.length < BRIEF_LIMITS.memberMinCount
      || body.members.length > BRIEF_LIMITS.memberMaxCount) {
    throw rejectRequest(R.countOutOfRange, "members",
      `members must be ${BRIEF_LIMITS.memberMinCount}-${BRIEF_LIMITS.memberMaxCount} items`);
  }
  const refs = new Set();
  const members = body.members.map((member, index) => {
    if (!member || typeof member !== "object") {
      throw rejectRequest(R.fieldType, "members[]", `members[${index}] must be an object`);
    }
    const refProblem = cleanIdViolation(member.ref, BRIEF_LIMITS.idMaxUTF16, R.refInvalid);
    if (refProblem) fail(refProblem, "members[].ref", `members[${index}].ref must be 1-64 clean chars`);
    if (refs.has(member.ref)) {
      // 不把 ref 值写进消息：ref 是想法 UUID，属于用户内容标识
      throw rejectRequest(R.refDuplicate, "members[].ref", `members[${index}].ref duplicates an earlier member`);
    }
    refs.add(member.ref);
    const textProblem = boundedTextViolation(member.text, BRIEF_LIMITS.memberTextMaxUTF16, R.memberTextLength);
    if (textProblem) fail(textProblem, "members[].text", `members[${index}].text must be 1-${BRIEF_LIMITS.memberTextMaxUTF16} UTF-16 units`);
    if (!MEMBER_SOURCES.has(member.source)) {
      throw rejectRequest(R.sourceInvalid, "members[].source", `members[${index}].source must be user/ai/legacy`);
    }
    return { ref: member.ref, text: member.text, source: member.source };
  });
  const removalsRaw = body.removals ?? [];
  if (!Array.isArray(removalsRaw)) {
    throw rejectRequest(R.fieldType, "removals", "removals must be an array");
  }
  if (removalsRaw.length > BRIEF_LIMITS.removalMaxCount) {
    throw rejectRequest(R.countOutOfRange, "removals", `removals must be ≤${BRIEF_LIMITS.removalMaxCount} items`);
  }
  const removals = removalsRaw.map((item, index) => {
    if (!item || typeof item !== "object") {
      throw rejectRequest(R.fieldType, "removals[]", `removals[${index}] must be an object`);
    }
    const refProblem = cleanIdViolation(item.ref, BRIEF_LIMITS.idMaxUTF16, R.refInvalid);
    if (refProblem) fail(refProblem, "removals[].ref", `removals[${index}].ref must be 1-64 clean chars`);
    const textProblem = boundedTextViolation(item.text, BRIEF_LIMITS.memberTextMaxUTF16, R.removalTextLength);
    if (textProblem) fail(textProblem, "removals[].text", `removals[${index}].text must be 1-${BRIEF_LIMITS.memberTextMaxUTF16} UTF-16 units`);
    return { ref: item.ref, text: item.text };
  });
  return {
    schemaVersion: 1,
    operationId: body.operationId,
    engineVersion: body.engineVersion,
    topic: { title: topic.title, userDefinition: topic.userDefinition ?? null, currentBrief: topic.currentBrief ?? null },
    members,
    removals,
  };
}

/**
 * 请求内证据编号（2026-12-22 P2-07）。线上简报失败里有一类是模型把成员 ref（想法 UUID）
 * 抄错、抄残或拼出了不存在的编号——长串不透明标识对模型不可靠。
 * 现在给模型看的成员一律是 m1…mn 的短编号（按请求里的成员顺序），服务端保留
 * 「短编号 → 原始 ref」的一一对应表；移出笔记只给正文、不给任何编号。
 */
export function buildBriefModelInput(parsed) {
  return {
    schemaVersion: parsed.schemaVersion,
    topic: parsed.topic,
    members: parsed.members.map((member, index) => ({
      ref: `m${index + 1}`,
      text: member.text,
      source: member.source,
    })),
    removals: parsed.removals.map((removal) => ({ text: removal.text })),
  };
}

/**
 * 把模型回显的 evidence.ref 映射回原始成员 ref。
 * 只认两种写法：请求内的短编号，或与某个成员原始 ref 完全一致的字符串。
 * 其余一律判 evidence_ref_not_allowed——不猜测、不就近替换、不静默放行。
 */
export function restoreBriefEvidenceRefs(output, parsed) {
  if (!output || typeof output !== "object" || !Array.isArray(output.evidence)) return { ok: true, output };
  const shortToRef = new Map(parsed.members.map((member, index) => [`m${index + 1}`, member.ref]));
  const memberRefs = new Set(parsed.members.map((member) => member.ref));
  const evidence = [];
  for (const item of output.evidence) {
    const ref = item && typeof item === "object" ? item.ref : undefined;
    let original = null;
    if (typeof ref === "string" && shortToRef.has(ref)) original = shortToRef.get(ref);
    else if (typeof ref === "string" && memberRefs.has(ref)) original = ref;
    else {
      const looksLikeShortId = typeof ref === "string" && /^m\d+$/i.test(ref);
      return { ok: false, reason: "evidence_ref_not_allowed", detail: looksLikeShortId ? "ref_out_of_range" : "ref_unknown" };
    }
    evidence.push({ ...item, ref: original });
  }
  return { ok: true, output: { ...output, evidence } };
}

/**
 * 证据失败细分（2026-12-21 执行包 A · 3.4）：只回答「错在哪一类」，不含任何用户内容。
 * evidence_ref_not_allowed：ref_is_removal（引用了被移出笔记）/ ref_is_index（用了序号而非 ref）/ ref_unknown
 * quote_not_verbatim：quote_from_removal（引用来自被移出笔记）/ quote_spans_members（跨成员拼接）/
 *                    quote_longer_than_member（比成员原文还长）/ quote_rewritten（其余 = 模型改写或编造）
 * 其余原因原样返回。真实性问题继续严格拒绝，这里只用于定位，不放松校验。
 */
export function describeBriefEvidenceFailure(output, parsedRequest) {
  const checked = validateBriefModelOutput(output, parsedRequest);
  if (!checked.malformed || !output || typeof output !== "object" || !Array.isArray(output.evidence)) {
    return checked.malformed ? checked.reason : null;
  }
  const removalTexts = parsedRequest.removals.map((item) => item.text);
  const memberTexts = parsedRequest.members.map((item) => item.text);
  const memberByRef = new Map(parsedRequest.members.map((item) => [item.ref, item.text]));
  for (const item of output.evidence) {
    if (!item || typeof item !== "object") continue;
    const ref = item.ref;
    const refIsMember = typeof ref === "string" && memberByRef.has(ref);
    if (!refIsMember) {
      if (parsedRequest.removals.some((removal) => removal.ref === ref)) return "evidence_ref_not_allowed.ref_is_removal";
      if (typeof ref === "number" || (typeof ref === "string" && /^m?\d+$/i.test(ref))) return "evidence_ref_not_allowed.ref_is_index";
      return "evidence_ref_not_allowed.ref_unknown";
    }
    const quote = typeof item.quote === "string" ? item.quote : "";
    if (!quote) return "quote_shape";
    const source = memberByRef.get(ref);
    if (alignQuoteToSource(quote, source)) continue;
    if (removalTexts.some((text) => alignQuoteToSource(quote, text))) return "quote_not_verbatim.quote_from_removal";
    // 取引用里若干个较短片段，看是否各自命中不同成员 → 模型把多条笔记拼成一句
    const probes = [];
    for (let start = 0; start + 6 <= quote.length; start += 6) probes.push(quote.slice(start, start + 6));
    const hitIndexes = new Set(probes.flatMap((probe) => memberTexts
      .flatMap((text, index) => (text.includes(probe) ? [index] : []))));
    if (hitIndexes.size >= 2) return "quote_not_verbatim.quote_spans_members";
    if (quote.length > source.length) return "quote_not_verbatim.quote_longer_than_member";
    return "quote_not_verbatim.quote_rewritten";
  }
  return checked.reason;
}

/**
 * 校验模型输出。规则：
 * - brief.definition 非空且 ≤240 UTF-16；exclusions 每条 ≤40、≤6 条、去空去重；
 * - evidence 1-4 条，ref 必须来自 members，quote 必须是该成员原文的逐字子串；
 * - 任何字段违规返回 { malformed, reason }。
 */
export function validateBriefModelOutput(output, parsedRequest) {
  if (!output || typeof output !== "object") return { malformed: true, reason: "not_object" };
  // operationId 属响应封套，服务端回填请求值（模型回显不影响客户端）；
  // 致命校验只保留内容契约：definition/exclusions/evidence 逐字回源。
  const brief = output.brief;
  if (!brief || typeof brief !== "object") return { malformed: true, reason: "brief_missing" };
  if (!isBoundedText(brief.definition, BRIEF_LIMITS.briefDefinitionMaxUTF16)) {
    return { malformed: true, reason: "definition_shape" };
  }
  const exclusionsRaw = brief.exclusions;
  if (!Array.isArray(exclusionsRaw) || exclusionsRaw.length > BRIEF_LIMITS.exclusionMaxCount) {
    return { malformed: true, reason: "exclusions_shape" };
  }
  const exclusions = [];
  for (const item of exclusionsRaw) {
    if (typeof item !== "string") return { malformed: true, reason: "exclusion_shape" };
    const trimmed = item.trim();
    if (!trimmed) continue;
    if (trimmed.length > BRIEF_LIMITS.exclusionMaxUTF16) return { malformed: true, reason: "exclusion_too_long" };
    if (!exclusions.includes(trimmed)) exclusions.push(trimmed);
  }
  const textByRef = new Map(parsedRequest.members.map((m) => [m.ref, m.text]));
  const evidenceRaw = output.evidence;
  if (!Array.isArray(evidenceRaw) || evidenceRaw.length === 0 || evidenceRaw.length > BRIEF_LIMITS.evidenceMaxCount) {
    return { malformed: true, reason: "evidence_shape" };
  }
  const evidence = [];
  const seenRefs = new Set();
  for (const item of evidenceRaw) {
    if (!item || typeof item !== "object" || typeof item.ref !== "string" || !textByRef.has(item.ref)) {
      return { malformed: true, reason: "evidence_ref_not_allowed" };
    }
    if (seenRefs.has(item.ref)) return { malformed: true, reason: "evidence_ref_duplicated" };
    seenRefs.add(item.ref);
    if (typeof item.quote !== "string" || !item.quote.length) {
      return { malformed: true, reason: "quote_shape" };
    }
    // 排版微差对齐回原文精确子串（quoteAlignment.js）；对不上仍拒绝。
    const aligned = alignQuoteToSource(item.quote, textByRef.get(item.ref));
    if (!aligned) return { malformed: true, reason: "quote_not_verbatim" };
    // 长度是传输规范不是证据问题：对齐命中的长引用截断入库，不让已核对笔记无限重试。
    let quote = aligned.length > BRIEF_LIMITS.quoteMaxUTF16
      ? aligned.slice(0, BRIEF_LIMITS.quoteMaxUTF16) : aligned;
    if (/[\uD800-\uDBFF]$/.test(quote)) quote = quote.slice(0, -1);
    evidence.push({ ref: item.ref, quote });
  }
  return { brief: { definition: brief.definition, exclusions }, evidence };
}
