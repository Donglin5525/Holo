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
