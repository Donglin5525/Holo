/**
 * AI 调用日志的安全投影（2026-12-19 后端优化执行包 A1）。
 *
 * 默认拒绝：只有本文件白名单里的键、且值的类型 / 范围 / 枚举校验通过，才会进入日志。
 * 用户正文、messages、choices、提示词、图片音频内容、原文引用、工具参数或结果、
 * 凭证、上游响应体、任意嵌套对象一律不进日志——未知用途与新功能不自动获得采集权限。
 *
 * 三处使用，保证新旧记录来自同一份安全记录：
 *   1. 调用方入口做一次减量（app.js 只传元数据）；
 *   2. 日志存储层在写缓存 / 写库之前做最终约束（adminLogStore）；
 *   3. 历史行读取时再过一遍（旧格式里的正文不会随读接口外泄）。
 *
 * 仍然保留的诊断能力：条数、角色序列、输入输出长度、结束原因、阶段与结果枚举、
 * 受控错误码与状态、额度快照、审核标签、随机追踪号。
 */

// 受控标识：字母数字开头，含 _ . : / -。用于阶段、原因码、模型名、用途等枚举值。
const CODE_PATTERN = /^[A-Za-z0-9][A-Za-z0-9_.:/-]*$/;
// 随机追踪号：客户端或服务端生成的 runId / stepId / taskId，不允许自由文本。
const IDENTIFIER_PATTERN = /^[A-Za-z0-9][A-Za-z0-9_.:-]*$/;
const ISO_TIME_PATTERN = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:\d{2})$/;
const MESSAGE_ROLES = new Set(["system", "user", "assistant", "tool", "function", "developer"]);

// 上游失败类别（A2 供应商适配器给出）：固定枚举，不在表内的一律丢弃。
const FAILURE_CLASSES = new Set([
  "deterministic", "auth", "rate_limited", "transient", "timeout", "network", "client_abort", "malformed_response",
]);

// 历史行里无法解析的错误文本：不回显原文，用固定枚举占位。
export const LEGACY_ERROR_UNREADABLE = "LEGACY_ERROR_UNREADABLE";

function codeRule(maxLength = 64) {
  return (value) =>
    typeof value === "string" && value.length <= maxLength && CODE_PATTERN.test(value) ? value : undefined;
}

function identifierRule(maxLength = 128) {
  return (value) =>
    typeof value === "string" && value.length <= maxLength && IDENTIFIER_PATTERN.test(value) ? value : undefined;
}

function integerRule(max = 1_000_000_000) {
  return (value) => (Number.isSafeInteger(value) && value >= 0 && value <= max ? value : undefined);
}

function booleanRule(value) {
  return typeof value === "boolean" ? value : undefined;
}

function numberRule(min, max) {
  return (value) => (Number.isFinite(value) && value >= min && value <= max ? value : undefined);
}

function isoTimeRule(value) {
  return typeof value === "string" && value.length <= 40 && ISO_TIME_PATTERN.test(value) ? value : undefined;
}

function enumRule(allowed) {
  return (value) => (typeof value === "string" && allowed.has(value) ? value : undefined);
}

function listRule(itemRule, maxLength) {
  return (value) => {
    if (!Array.isArray(value) || value.length > maxLength) return undefined;
    const items = [];
    for (const item of value) {
      const valid = itemRule(item);
      if (valid !== undefined) items.push(valid);
    }
    return items;
  };
}

// 审核标签来自审核服务而非用户输入：允许任意非控制字符，但限长、限数量。
const labelRule = (value) =>
  typeof value === "string" && value.length >= 1 && value.length <= 32 && !/[\u0000-\u001f\u007f]/.test(value)
    ? value
    : undefined;

/** 响应格式：字符串枚举、{ type } 对象或 null，统一收敛为类型枚举。 */
function responseFormatRule(value) {
  if (value === null) return null;
  if (typeof value === "string") return codeRule(32)(value);
  if (value && typeof value === "object") return codeRule(32)(value.type);
  return undefined;
}

/** request 侧白名单：全部为无用户内容的元数据。 */
const REQUEST_RULES = {
  stage: codeRule(),
  messageCount: integerRule(),
  messageRoles: listRule(enumRule(MESSAGE_ROLES), 1024),
  contentLength: integerRule(),
  responseFormat: responseFormatRule,
  temperature: numberRule(0, 2),
  maxTokens: integerRule(),
  runId: identifierRule(),
  stepId: identifierRule(),
  taskId: identifierRule(),
  requestId: identifierRule(),
  round: integerRule(),
  attempt: integerRule(),
  catalogSize: integerRule(),
  anchorCount: integerRule(),
  // 想法语义关联（2026-12-21）：候选规模分桶与协议版本，定位「哪种候选档容易失败」
  candidateCount: integerRule(),
  schemaVersion: integerRule(),
};

// 「一个发现」闸门结论：布尔、原因枚举、额度计数；来自模型草稿的 criteria 不在白名单内。
const GATE_RULES = {
  accepted: booleanRule,
  reason: codeRule(),
  noneReason: codeRule(),
  retried: booleanRule,
  quota: (value) => {
    const projected = applyRules({ used: integerRule(), limit: integerRule(), tier: codeRule() }, value);
    return Object.keys(projected).length > 0 ? projected : undefined;
  },
};

/** response 侧白名单：状态性摘要、额度快照与审核结果，无用户内容。 */
const STAGE_MS_RULES = {
  receive: integerRule(),
  preprocess: integerRule(),
  moderate: integerRule(),
  model: integerRule(),
  validate: integerRule(),
};

const RESPONSE_RULES = {
  stage: codeRule(),
  outcome: codeRule(),
  status: codeRule(48),
  finishReason: codeRule(32),
  contentLength: integerRule(),
  reasoningLength: integerRule(),
  toolCallCount: integerRule(),
  anchorCount: integerRule(),
  assignmentCount: integerRule(),
  catalogSize: integerRule(),
  resultCount: integerRule(),
  transactionCount: integerRule(),
  taskCount: integerRule(),
  idempotencyHit: booleanRule,
  hasThought: booleanRule,
  upgradeAvailable: booleanRule,
  moderationBlocked: booleanRule,
  runId: identifierRule(),
  stepId: identifierRule(),
  labels: listRule(labelRule, 16),
  riskLevel: codeRule(),
  imageType: codeRule(),
  unrelatedCategory: codeRule(32),
  captureIntent: codeRule(),
  confidence: numberRule(0, 100),
  gate: (value) => {
    const projected = applyRules(GATE_RULES, value);
    return Object.keys(projected).length > 0 ? projected : undefined;
  },
  // 截图识别各阶段耗时（2026-12-22 P2-09）：只收固定键的非负整数毫秒
  stageMs: (value) => {
    const projected = applyRules(STAGE_MS_RULES, value);
    return Object.keys(projected).length > 0 ? projected : undefined;
  },
  imageBytes: integerRule(),
  // 额度快照（QUOTA_EXCEEDED / ASR_DURATION_EXCEEDED 的 details）
  quotaType: codeRule(),
  tier: codeRule(),
  limit: integerRule(),
  used: integerRule(),
  remaining: integerRule(),
  resetAt: isoTimeRule,
  period: codeRule(),
  maxSeconds: numberRule(0, 7 * 86400),
  actualSeconds: numberRule(0, 7 * 86400),
  reason: codeRule(),
  // 想法语义关联单候选保守降级计数（2026-12-27）：纯非负整数，无用户内容
  quoteDowngrades: integerRule(),
  missingDecisionDowngrades: integerRule(),
};

function applyRules(rules, source) {
  const projected = {};
  if (!source || typeof source !== "object" || Array.isArray(source)) return projected;
  for (const [key, rule] of Object.entries(rules)) {
    const value = rule(source[key]);
    if (value !== undefined) projected[key] = value;
  }
  return projected;
}

/** 多模态 content 的文本长度：字符串取长度，分段数组只累计文本段，其余记 0。 */
export function messageContentLength(content) {
  if (typeof content === "string") return content.length;
  if (Array.isArray(content)) {
    return content.reduce(
      (total, part) => total + (part && typeof part === "object" && typeof part.text === "string" ? part.text.length : 0),
      0,
    );
  }
  return 0;
}

/**
 * request 侧安全投影。传入 messages 时只推导条数 / 角色 / 文本长度，不保留任何内容；
 * 调用方已给出的合法元数据优先。
 */
export function projectRequestMeta(source) {
  const projected = applyRules(REQUEST_RULES, source);
  const messages = source && typeof source === "object" && Array.isArray(source.messages) ? source.messages : null;
  if (messages) {
    const derived = {
      messageCount: messages.length,
      messageRoles: listRule(enumRule(MESSAGE_ROLES), 1024)(messages.map((message) => message?.role)),
      contentLength: messages.reduce((total, message) => total + messageContentLength(message?.content), 0),
    };
    for (const [key, value] of Object.entries(derived)) {
      if (!(key in projected) && value !== undefined) projected[key] = value;
    }
  }
  return Object.keys(projected).length > 0 ? projected : null;
}

/**
 * response 侧安全投影。兼容三种历史形状：
 *   - 元数据对象（现有调用方）；
 *   - 原始 completion（含 choices）：只推导结束原因与输出长度；
 *   - 流式 / 语音的纯文本（text）：只保留长度。
 */
export function projectResponseMeta(source) {
  if (typeof source === "string") {
    return { contentLength: source.length };
  }
  if (!source || typeof source !== "object" || Array.isArray(source)) return null;
  const projected = applyRules(RESPONSE_RULES, source);
  const choice = Array.isArray(source.choices) ? source.choices[0] : null;
  if (choice && typeof choice === "object") {
    const derived = {
      finishReason: codeRule(32)(choice.finish_reason),
      contentLength: integerRule()(messageContentLength(choice.message?.content)),
      reasoningLength: integerRule()(messageContentLength(choice.message?.reasoning_content)),
      toolCallCount: integerRule()(Array.isArray(choice.message?.tool_calls)
        ? choice.message.tool_calls.length
        : (choice.message ? 0 : undefined)),
      moderationBlocked: source.moderation_blocked === true ? true : undefined,
    };
    for (const [key, value] of Object.entries(derived)) {
      if (!(key in projected) && value !== undefined) projected[key] = value;
    }
  }
  if (typeof source.text === "string" && !("contentLength" in projected)) {
    projected.contentLength = source.text.length;
  }
  return Object.keys(projected).length > 0 ? projected : null;
}

/**
 * error 侧安全投影：只留受控错误码与 HTTP 状态。message 可能夹带上游回显或用户内容，一律不留。
 * 有 code 但不符合受控格式的记为 UNSTRUCTURED_CODE，便于发现未登记的错误码；
 * 历史行里的纯文本错误记为 LEGACY_ERROR_UNREADABLE，不回显原文。
 */
export function projectErrorMeta(error, { legacy = false } = {}) {
  if (error == null) return null;
  if (typeof error !== "object" || Array.isArray(error)) {
    return { code: legacy ? LEGACY_ERROR_UNREADABLE : "UNKNOWN" };
  }
  const projected = { code: codeRule()(error.code) ?? (error.code == null ? "UNKNOWN" : "UNSTRUCTURED_CODE") };
  const status = error.status;
  if (Number.isInteger(status) && status >= 100 && status <= 599) projected.status = status;
  // 云任务单次调用层（A2）的受控分类：上游 HTTP 状态与失败类别，均为整数 / 枚举，无用户内容
  const upstreamStatus = error.upstreamStatus;
  if (Number.isInteger(upstreamStatus) && upstreamStatus >= 100 && upstreamStatus <= 599) {
    projected.upstreamStatus = upstreamStatus;
  }
  if (typeof error.failureClass === "string" && FAILURE_CLASSES.has(error.failureClass)) {
    projected.failureClass = error.failureClass;
  }
  return projected;
}

/** 上游 usage → 落库形状；非对象或缺 token 数字段时返回 null（未知用量不伪造为零）。 */
export function normalizeUsage(usage) {
  if (!usage || typeof usage !== "object") return null;
  const promptTokens = integerRule()(usage.prompt_tokens);
  const completionTokens = integerRule()(usage.completion_tokens);
  if (promptTokens == null && completionTokens == null) return null;
  return {
    promptTokens,
    completionTokens,
    cachedTokens: integerRule()(usage.prompt_tokens_details?.cached_tokens) ?? null,
    reasoningTokens: integerRule()(usage.completion_tokens_details?.reasoning_tokens) ?? null,
  };
}
