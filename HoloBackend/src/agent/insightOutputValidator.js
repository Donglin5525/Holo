// 周期回放（period_replay）输出的基础校验。
//
// 为什么服务端也要校验：流/任务「成功」即提交额度，而 iOS 解析器在事后才判断内容可不可用，
// 一旦模型吐了坏 JSON，用户就是「额度已扣、拿到失败」（2026-12-04 洞察可信度方案 M1）。
//
// 口径刻意比 iOS 宽：只拦「肯定无法展示」的输出，其余细则（卡片字段、证据等）仍以 iOS
// MemoryInsightResponseParser 为真相源，避免服务端把 iOS 本可接受的输出拒掉、白白多付一次。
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
 * @returns {{ ok: true } | { ok: false, reason: "empty" | "invalid_json" | "invalid_schema" }}
 */
export function checkInsightOutput(output) {
  if (typeof output !== "string" || output.trim() === "") return { ok: false, reason: "empty" };

  for (const candidate of parseCandidates(output)) {
    const payload = tryParseObject(candidate);
    if (!payload) continue;
    return isUsablePayload(payload) ? { ok: true } : { ok: false, reason: "invalid_schema" };
  }
  return { ok: false, reason: "invalid_json" };
}

function isUsablePayload(payload) {
  const { title, summary, cards } = payload;
  if (typeof title !== "string" || title.trim() === "") return false;
  if (typeof summary !== "string" || summary.trim() === "") return false;
  // 按字符数而非 UTF-16 码元计，与 Swift String.count 同口径
  if ([...summary].length > INSIGHT_SUMMARY_MAX_CHARS) return false;
  if (!Array.isArray(cards)) return false;
  return cards.length >= INSIGHT_CARDS_MIN && cards.length <= INSIGHT_CARDS_MAX;
}
