// 周期回放（period_replay）输出的基础校验。
//
// 为什么服务端也要校验：流/任务「成功」即提交额度，而 iOS 解析器在事后才判断内容可不可用，
// 一旦模型吐了坏 JSON，用户就是「额度已扣、拿到失败」（2026-12-04 洞察可信度方案 M1）。
//
// 与 iOS MemoryInsightPayload 的必填字段及枚举同步。省略空数组的旧输出在此补齐，
// 证据、正文和卡片类型均不能猜测，格式错误走已有的单次修复和额度释放路径。
// 取 JSON 的三层降级与 iOS 一致：原文 → ```json 代码块 → 首个 { 到最后一个 }。

export const INSIGHT_SUMMARY_MAX_CHARS = 240;
export const INSIGHT_CARDS_MIN = 1;
export const INSIGHT_CARDS_MAX = 8;

function extractCodeBlock(text) {
  const open = text.indexOf("```json");
  if (open < 0) return null;
  const after = text.slice(open + "```json".length);
  const close = after.indexOf("```");
  if (close < 0) return null;
  return after.slice(0, close).trim();
}

function extractFirstBraces(text) {
  const start = text.indexOf("{");
  const end = text.lastIndexOf("}");
  if (start < 0 || end < start) return null;
  return text.slice(start, end + 1);
}

function parseCandidates(raw) {
  const candidates = [raw];
  const block = extractCodeBlock(raw);
  if (block && block !== raw) candidates.push(block);
  const braces = extractFirstBraces(raw);
  if (braces && !candidates.includes(braces)) candidates.push(braces);
  return candidates;
}

function tryParseObject(text) {
  try {
    const value = JSON.parse(text.trim());
    return value && typeof value === "object" && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
}

/**
 * @param {unknown} output 模型返回的文本
 * @returns {{ ok: true, output: string } | { ok: false, reason: "empty" | "invalid_json" | "invalid_schema" }}
 */
export function checkInsightOutput(output) {
  if (typeof output !== "string" || output.trim() === "") return { ok: false, reason: "empty" };

  for (const candidate of parseCandidates(output)) {
    const payload = tryParseObject(candidate);
    if (!payload) continue;
    if (!isUsablePayload(payload)) return { ok: false, reason: "invalid_schema" };
    if (payload.suggestedQuestions === undefined) payload.suggestedQuestions = [];
    for (const card of payload.cards) {
      if (card.evidence === undefined) card.evidence = [];
    }
    return { ok: true, output: JSON.stringify(payload) };
  }
  return { ok: false, reason: "invalid_json" };
}

const cardTypes = new Set(["habit", "finance", "task", "thought", "milestone", "cross_domain", "overview", "anomaly"]);
const severity = new Set(["info", "warning", "critical"]);
const text = value => typeof value === "string";
const required = value => text(value) && value.trim().length > 0;
const strings = value => Array.isArray(value) && value.every(text);
const graphemes = new Intl.Segmenter("zh", { granularity: "grapheme" });

function validEvidence(item) {
  return required(item?.id) && required(item.label)
    && (item.date == null || text(item.date))
    && (item.sourceType == null || text(item.sourceType))
    // 真实记录关联只由本地后处理写入，不采信模型传入的标识。
    && item.matchedSourceId == null;
}

function validCard(card) {
  if (!required(card?.id) || !cardTypes.has(card.type) || !required(card.title) || !required(card.body)) return false;
  if (card.evidence !== undefined && (!Array.isArray(card.evidence) || !card.evidence.every(validEvidence))) return false;
  if (card.anomalySeverity != null && !severity.has(card.anomalySeverity)) return false;
  if (![card.suggestedQuestion, card.moduleHint, card.patternType].every(v => v == null || text(v))) return false;
  const candidate = card.memoryCandidate;
  return candidate == null || [candidate.subjectKey, candidate.semanticType, candidate.displaySummary, candidate.aiUseSummary].every(text);
}

function isUsablePayload({ title, summary, cards, suggestedQuestions, usedMemoryIDs }) {
  if (!required(title) || !required(summary)) return false;
  // Swift String.count 以扩展字素簇计数，包括组合表情。
  let count = 0;
  for (const _ of graphemes.segment(summary)) if (++count > INSIGHT_SUMMARY_MAX_CHARS) return false;
  if (suggestedQuestions !== undefined && !strings(suggestedQuestions)) return false;
  if (usedMemoryIDs != null && !strings(usedMemoryIDs)) return false;
  return Array.isArray(cards) && cards.length >= INSIGHT_CARDS_MIN && cards.length <= INSIGHT_CARDS_MAX
    && cards.every(validCard) && new Set(cards.map(card => card.id)).size === cards.length;
}
