import { alignQuoteToSource } from "./quoteAlignment.js";
import { THOUGHT_REJECT_REASONS as R, rejectRequest, cleanIdViolation, boundedTextViolation, titleViolation } from "./requestRules.js";

/**
 * 想法主题洞察 V3 /v1/thoughts/topic-name 与 /v1/thoughts/topic-summary 输入/输出契约
 * （主方案 docs/thoughts/plans/2026-09-10-Holo想法本地语义图谱V3-完整实施方案-GLM.md §5.2/§4.4/§4.5）。
 *
 * 最小发送原则（§5.2）：新 Topic 命名最多 8 条代表想法；Topic 摘要最多 12 条
 * 代表想法（大主题分层摘要，永不一次上传全部）。代表片段 ≤240 UTF-16（v2 命名 ≤8000）。
 *
 * 校验器是纯函数：只做结构、长度与逐字证据校验，不触碰网络与存储。
 * JS 字符串下标即 UTF-16 单位，与协议的 rangeUTF16 语义天然一致。
 * 请求校验的拒绝原因走 requestRules 的受控枚举（2026-12-19 B2），错误消息不再拼接 ref 值。
 */

export const TOPIC_NAME_LIMITS = Object.freeze({
  requestBodyMaxBytes: 256 * 1024,
  representativeMaxCount: 8,
  representativeTextMaxUTF16: 240,
  nameMaxUTF16: 32,
  idMaxUTF16: 64,
});

export const TOPIC_SUMMARY_LIMITS = Object.freeze({
  requestBodyMaxBytes: 64 * 1024,
  topicTitleMaxUTF16: 32,
  representativeMaxCount: 12,
  representativeTextMaxUTF16: 240,
  summaryMaxUTF16: 240,
  viewpointMaxCount: 4,
  viewpointQuoteMaxUTF16: 120,
  idMaxUTF16: 64,
});

/** 输出校验仍用布尔形态的规则：口径与请求侧一致，但不要求非空白。 */
function isCleanShortString(value, maxLength) {
  if (typeof value !== "string" || value.length === 0 || value.length > maxLength) return false;
  // eslint-disable-next-line no-control-regex
  return !/[\u0000-\u001f\u007f]/.test(value);
}

/** 正文类字符串：允许换行，拒绝其他控制字符，长度受限。 */
function isBoundedText(value, maxLength) {
  if (typeof value !== "string" || value.length === 0 || value.length > maxLength) return false;
  // eslint-disable-next-line no-control-regex
  return !/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/.test(value);
}

/** 代表想法数组：ref 白名单原料 + 逐字证据的对齐目标。 */
function parseRepresentatives(value, limits, label) {
  if (!Array.isArray(value)) {
    throw rejectRequest(R.fieldType, `${label}`, `${label} must be a non-empty array`);
  }
  if (value.length === 0) {
    throw rejectRequest(R.countOutOfRange, `${label}`, `${label} must be a non-empty array`);
  }
  if (value.length > limits.representativeMaxCount) {
    throw rejectRequest(R.countOutOfRange, `${label}`, `${label} exceed ${limits.representativeMaxCount}`);
  }
  const refs = new Set();
  return value.map((rep, index) => {
    if (!rep || typeof rep !== "object") {
      throw rejectRequest(R.fieldType, `${label}[]`, `${label}[${index}] must be an object`);
    }
    const refProblem = cleanIdViolation(rep.ref, limits.idMaxUTF16, R.refInvalid);
    if (refProblem) {
      throw rejectRequest(refProblem.reason, `${label}[].ref`, `${label}[${index}].ref invalid`);
    }
    if (refs.has(rep.ref)) {
      // 不把 ref 值写进消息：ref 是想法 UUID，属于用户内容标识
      throw rejectRequest(R.refDuplicate, `${label}[].ref`, `${label}[${index}].ref duplicates an earlier representative`);
    }
    refs.add(rep.ref);
    const textProblem = boundedTextViolation(rep.text, limits.representativeTextMaxUTF16, R.representativeTextLength);
    if (textProblem) {
      throw rejectRequest(textProblem.reason, `${label}[].text`,
        `${label}[${index}].text must be 1-${limits.representativeTextMaxUTF16} UTF-16 units`);
    }
    return { ref: rep.ref, text: rep.text };
  });
}

function requireEnvelope(body, limits, allowV2 = false) {
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    throw rejectRequest(R.envelope, "body", "Request body must be an object");
  }
  if (body.schemaVersion !== 1 && !(allowV2 && body.schemaVersion === 2)) {
    throw rejectRequest(R.envelope, "schemaVersion", "schemaVersion must be 1");
  }
  const operationProblem = cleanIdViolation(body.operationId, limits.idMaxUTF16, R.operationId);
  if (operationProblem) {
    throw rejectRequest(operationProblem.reason, "operationId", "operationId must be 1-64 clean chars");
  }
  const engineProblem = cleanIdViolation(body.engineVersion, limits.idMaxUTF16, R.engineVersion);
  if (engineProblem) {
    throw rejectRequest(engineProblem.reason, "engineVersion", "engineVersion must be 1-64 clean chars");
  }
}

/**
 * 校验并归一化 /v1/thoughts/topic-name 请求体。
 * 返回 { schemaVersion, operationId, engineVersion, representatives }；非法请求抛 4xx。
 */
export function validateTopicNameRequest(body) {
  requireEnvelope(body, TOPIC_NAME_LIMITS, true);
  const representatives = parseRepresentatives(
    body.representatives, body.schemaVersion === 2 ? { ...TOPIC_NAME_LIMITS, representativeTextMaxUTF16: 8000 } : TOPIC_NAME_LIMITS, "representatives",
  );
  return {
    schemaVersion: body.schemaVersion,
    operationId: body.operationId,
    engineVersion: body.engineVersion,
    representatives,
  };
}

/**
 * 校验命名模型输出。规则：name 必须是 1-32 干净字符；
 * 不得原样复制任何代表片段（命名是归纳，不是搬运）。
 * 返回 { name } 或 { malformed, reason }。
 */
export function validateTopicNameOutput(output, parsedRequest) {
  if (!output || typeof output !== "object") return { malformed: true, reason: "not_object" };
  if (parsedRequest.schemaVersion === 2) {
    if (output.outcome === "no_topic") return { outcome: "no_topic", name: "", definition: "", members: [] };
    if (output.outcome !== "topic" || !isCleanShortString(output.name, 32)
        || !isBoundedText(output.definition, 240) || !Array.isArray(output.members)
        || output.members.length < 3 || output.members.length > 8) return { malformed: true, reason: "topic_evidence_shape" };
    const byRef = new Map(parsedRequest.representatives.map(r => [r.ref, r.text]));
    const seen = new Set(), texts = new Set(), members = [];
    for (const member of output.members) {
      const text = byRef.get(member?.ref);
      if (!text || seen.has(member.ref) || texts.has(text.trim()) || !isBoundedText(member.quote, 120)) return { malformed: true, reason: "member_invalid" };
      const start = text.indexOf(member.quote);
      if (start < 0) return { malformed: true, reason: "member_quote_invalid" };
      seen.add(member.ref); texts.add(text.trim());
      members.push({ ref: member.ref, quote: member.quote, rangeUTF16: [start, start + member.quote.length] });
    }
    return { outcome: "topic", name: output.name.trim(), definition: output.definition.trim(), members };
  }
  const name = output.name;
  if (!isCleanShortString(name, TOPIC_NAME_LIMITS.nameMaxUTF16)) {
    return { malformed: true, reason: "name_shape" };
  }
  const normalized = name.trim();
  if (normalized.length === 0) return { malformed: true, reason: "name_shape" };
  for (const rep of parsedRequest.representatives) {
    if (rep.text.includes(normalized)) {
      return { malformed: true, reason: "name_copies_representative" };
    }
  }
  return { name: normalized };
}

/**
 * 校验并归一化 /v1/thoughts/topic-summary 请求体。
 * 返回 { schemaVersion, operationId, engineVersion, topic, representatives }。
 */
export function validateTopicSummaryRequest(body) {
  requireEnvelope(body, TOPIC_SUMMARY_LIMITS);
  if (!body.topic || typeof body.topic !== "object") {
    throw rejectRequest(R.fieldType, "topic", "topic must be an object");
  }
  // 单行标题沿用既有口径：任何控制字符（含换行）都拒绝
  const titleProblem = titleViolation(body.topic.title, TOPIC_SUMMARY_LIMITS.topicTitleMaxUTF16, { lineBreaks: "forbid" });
  if (titleProblem) {
    throw rejectRequest(titleProblem.reason, "topic.title",
      `topic.title must be 1-${TOPIC_SUMMARY_LIMITS.topicTitleMaxUTF16} clean chars`);
  }
  const representatives = parseRepresentatives(
    body.representatives, TOPIC_SUMMARY_LIMITS, "representatives",
  );
  return {
    schemaVersion: 1,
    operationId: body.operationId,
    engineVersion: body.engineVersion,
    topic: { title: body.topic.title },
    representatives,
  };
}

/**
 * 校验摘要模型输出（方案 §4.5：摘要 + 反复出现的观点，均可溯源）。
 * 规则：
 * - summary 必须是 1-240 UTF-16 的正文文本；
 * - viewpoints 只允许请求中的 ref（拒绝模型自造来源）；
 * - quote 必须是所指代表片段的逐字子串，服务端从原文计算 rangeUTF16；
 * - viewpoints 缺失视为空（合法——主题可能太新没有反复观点）。
 * 返回 { summary, viewpoints } 或 { malformed, reason }。
 */
export function validateTopicSummaryOutput(output, parsedRequest) {
  if (!output || typeof output !== "object") return { malformed: true, reason: "not_object" };
  const summary = output.summary;
  if (!isBoundedText(summary, TOPIC_SUMMARY_LIMITS.summaryMaxUTF16)) {
    return { malformed: true, reason: "summary_shape" };
  }
  const raw = output.viewpoints;
  if (raw === undefined || raw === null) {
    return { summary, viewpoints: [] };
  }
  if (!Array.isArray(raw) || raw.length > TOPIC_SUMMARY_LIMITS.viewpointMaxCount) {
    return { malformed: true, reason: "viewpoints_shape" };
  }
  const byRef = new Map(parsedRequest.representatives.map((rep) => [rep.ref, rep.text]));
  const seen = new Set();
  const viewpoints = [];
  for (const item of raw) {
    if (!item || typeof item !== "object") return { malformed: true, reason: "viewpoint_not_object" };
    if (typeof item.ref !== "string" || !byRef.has(item.ref)) {
      return { malformed: true, reason: "viewpoint_ref_not_allowed" };
    }
    if (seen.has(item.ref)) return { malformed: true, reason: "viewpoint_ref_duplicated" };
    seen.add(item.ref);
    if (typeof item.quote !== "string" || item.quote.length === 0) {
      return { malformed: true, reason: "quote_shape" };
    }
    const text = byRef.get(item.ref);
    // 排版微差对齐回原文精确子串（quoteAlignment.js）；下标是原文的确定性结果，
    // 不依赖模型做 UTF-16 算术；长度超限截断（传输规范，不让已核对内容无限重试）。
    const aligned = alignQuoteToSource(item.quote, text);
    if (!aligned) return { malformed: true, reason: "quote_not_verbatim" };
    let quote = aligned.length > TOPIC_SUMMARY_LIMITS.viewpointQuoteMaxUTF16
      ? aligned.slice(0, TOPIC_SUMMARY_LIMITS.viewpointQuoteMaxUTF16) : aligned;
    if (/[\uD800-\uDBFF]$/.test(quote)) quote = quote.slice(0, -1);
    const start = text.indexOf(quote);
    viewpoints.push({ ref: item.ref, quote, rangeUTF16: [start, start + quote.length] });
  }
  return { summary, viewpoints };
}
