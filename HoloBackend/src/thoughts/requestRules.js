import { GatewayError } from "../errors.js";

/**
 * 想法三入口（类别定义 / 语义关联 / 主题命名与摘要）共享的文本规则。
 *
 * 2026-12-19 B2 请求治理：三个校验器各自维护过一份 isCleanShortString / isBoundedText，
 * 失败时只会抛「某字段 exceeds N UTF-16 units」，既分不清是超长、空串还是控制字符，
 * 又把 ref 值拼进错误消息。这里把规则收成一处，结论一律用「受控原因枚举」表达：
 * 只能是本文件列出的常量，永不携带用户内容，可直接进服务端日志做聚合统计。
 *
 * 长度口径：JS 字符串下标即 UTF-16 单位，与协议的 rangeUTF16 语义一致。
 * 控制字符口径与既有校验器保持一致，不放宽也不额外收紧：
 *   标识串（ref / operationId 等）：拒绝全部 C0 控制字符与 DEL；
 *   正文：允许 \t \n \r，拒绝其余 C0 与 DEL。
 */

/**
 * 请求规则版本：进入证据冷却指纹。校验规则一变（放宽或收紧），同一证据的旧冷却即失效，
 * 客户端获得一次重试机会。改任何校验结论时递增。
 * b2.2（2026-12-23）：引用排版归一升级（全半角标点+首尾引号/省略号剥离）+ 正向候选缺 quote 单候选降级。
 */
export const THOUGHT_REQUEST_RULES_VERSION = "b2.2";

/** 拒绝原因全集（封闭集合；日志聚合键，新增须同步接口约定 §11）。 */
export const THOUGHT_REJECT_REASONS = Object.freeze({
  // 封套
  envelope: "envelope",
  operationId: "operation_id",
  engineVersion: "engine_version",
  revision: "revision",
  json: "json_invalid",
  bodyBytes: "body_bytes",
  // 标题
  titleLength: "title_length",
  titleControlChar: "title_control_char",
  // 正文（按字段分长度枚举，方便按字段聚合；空/控制字符/类型不分字段）
  memberTextLength: "member_text_length",
  removalTextLength: "removal_text_length",
  definitionLength: "definition_length",
  summaryLength: "summary_length",
  targetTextLength: "target_text_length",
  representativeTextLength: "representative_text_length",
  textType: "text_type",
  textEmpty: "text_empty",
  textControlChar: "text_control_char",
  // 标识与枚举
  refInvalid: "ref_invalid",
  refDuplicate: "ref_duplicate",
  sourceInvalid: "source_invalid",
  kindInvalid: "kind_invalid",
  definitionSourceInvalid: "definition_source_invalid",
  relationCrossField: "relation_cross_field",
  countOutOfRange: "count_out_of_range",
  fieldType: "field_type",
  unknown: "unknown",
});

const CONTROL_CHARS = /[\u0000-\u001f\u007f]/; // eslint-disable-line no-control-regex
const TEXT_FORBIDDEN_CHARS = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/; // eslint-disable-line no-control-regex
// 不成对的 UTF-16 代理项：JSON 解析可以产生，Swift 字符串不可能发出；
// 进入模型或存储会被静默替换成 U+FFFD，逐字证据从此对不上，按非法字符拒绝。
const UNPAIRED_SURROGATE = /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/;

/**
 * 构造带受控原因的 400 错误。
 * 原因挂在错误对象自有属性上（不进 details），createErrorResponse 不会把它写进响应体：
 * 旧客户端看到的仍是 { code: "INVALID_REQUEST", message }，原因只供服务端统计。
 */
export function rejectRequest(reason, field, message) {
  const error = new GatewayError("INVALID_REQUEST", message, 400);
  error.rejectReason = reason;
  error.rejectField = field;
  return error;
}

/** 从任意错误里取出受控原因；不是本模块产出的错误一律归 unknown。 */
export function rejectReasonOf(error) {
  return Object.values(THOUGHT_REJECT_REASONS).includes(error?.rejectReason)
    ? error.rejectReason
    : THOUGHT_REJECT_REASONS.unknown;
}

export function rejectFieldOf(error) {
  return typeof error?.rejectField === "string" ? error.rejectField : null;
}

/** 标识串：非空、不超长、不含任何控制字符。invalidReason 由调用方按字段指定。 */
export function cleanIdViolation(value, maxLength, invalidReason) {
  if (typeof value !== "string") return { reason: THOUGHT_REJECT_REASONS.fieldType };
  if (value.length === 0 || value.length > maxLength) return { reason: invalidReason };
  if (CONTROL_CHARS.test(value)) return { reason: invalidReason };
  return null;
}

/**
 * 正文：非空、不超长、不含禁止的控制字符或不成对代理项。
 * lengthReason 由调用方按字段指定（title_length / member_text_length / …）；
 * 纯空白正文算空——对模型没有信息量，客户端本就应在本地剔除。
 */
export function boundedTextViolation(value, maxLength, lengthReason) {
  if (typeof value !== "string") return { reason: THOUGHT_REJECT_REASONS.textType };
  if (value.length === 0 || value.length > maxLength) return { reason: lengthReason };
  if (TEXT_FORBIDDEN_CHARS.test(value)) return { reason: THOUGHT_REJECT_REASONS.textControlChar };
  if (UNPAIRED_SURROGATE.test(value)) return { reason: THOUGHT_REJECT_REASONS.textControlChar };
  if (value.trim().length === 0) return { reason: THOUGHT_REJECT_REASONS.textEmpty };
  return null;
}

/**
 * 标题：与正文同规则，但原因落在标题自己的枚举上。
 * lineBreaks = "forbid" 时连 \t \n \r 也拒绝（单行标题的既有口径，主题摘要的 topic.title 用）。
 */
export function titleViolation(value, maxLength, { lengthReason = THOUGHT_REJECT_REASONS.titleLength,
  controlReason = THOUGHT_REJECT_REASONS.titleControlChar, lineBreaks = "allow" } = {}) {
  if (typeof value !== "string") return { reason: THOUGHT_REJECT_REASONS.textType };
  if (value.length === 0 || value.length > maxLength || value.trim().length === 0) return { reason: lengthReason };
  const forbidden = lineBreaks === "forbid" ? CONTROL_CHARS : TEXT_FORBIDDEN_CHARS;
  if (forbidden.test(value)) return { reason: controlReason };
  if (UNPAIRED_SURROGATE.test(value)) return { reason: controlReason };
  return null;
}
