/**
 * 模型引用对齐回原文（2026-10-19 brief 空转根治）。
 *
 * 证据契约不变：最终入库的引用必须是原文的精确子串。变化的只是把「排版级微差」
 * 的修正从模型侧挪到服务端——空白多少、大小写、弯/直/中文引号形态这类差异
 * 不再整体拒绝（生产实锤：quote_not_verbatim 是 brief/relate 502 的绝对主因，
 * qwen 对逐字复制的遵循度撑不起硬校验）。对齐不上返回 null，调用方照旧拒绝：
 * 不做模糊/相似匹配，排版之外的任何字符差异都视为模型在改写。
 */

// 弯引号/中文引号归一为直引号：排版差异，非内容差异。
const FLAT_QUOTES = new Map([
  ["\u201C", "\""], ["\u201D", "\""], ["\u2018", "'"], ["\u2019", "'"],
  ["\u300C", "\""], ["\u300D", "\""], ["\u300E", "\""], ["\u300F", "\""],
]);

// 全角/半角标点归一：纯排版形态差异，非内容差异；切回原文仍经 map 取精确子串。
const FLAT_PUNCTUATION = new Map([
  ["，", ","], ["。", "."], ["？", "?"], ["！", "!"],
  ["：", ":"], ["；", ";"], ["（", "("], ["）", ")"], ["～", "~"],
]);

/** 归一化文本 + 原文下标映射（归一化串第 i 个字符来自原文 map[i]）。 */
function normalizedWithMap(s) {
  const chars = [];
  const map = [];
  for (let i = 0; i < s.length; i++) {
    const ch = s[i];
    if (/\s/.test(ch)) continue;
    chars.push((FLAT_QUOTES.get(ch) ?? FLAT_PUNCTUATION.get(ch) ?? ch).toLowerCase());
    map.push(i);
  }
  return { text: chars.join(""), map };
}

// ───────────────────────── 以下为「引用包装」容忍（C2 候选改动，线上未启用） ─────────────────────────
// 2026-12-19 C2 前置实测：模型习惯把抄来的引用包在引号里、或在首尾加省略号
// 表示「截取自更长原文」。这些是引用的包装记号，不是原文内容——合成文本实测，只要带上
// 其中任何一种，对齐即失败、整批 502，而证据本身是真的。精确命中优先；只有精确命中不成立时
// 才剥掉首尾包装再对齐。中间的省略号（把两段不相邻的原文拼起来）不剥：那不是连续子串。
const WRAPPING_QUOTES = new Set(["\u0022", "\u0027", "\u201C", "\u201D", "\u2018", "\u2019",
  "\u300C", "\u300D", "\u300E", "\u300F", "\u300A", "\u300B", "\u00AB", "\u00BB", "\u3008", "\u3009"]);
const LEADING_WRAP = /^[\s…\.\u2026]*[\u0022\u0027\u201C\u2018\u300C\u300E\u300A\u00AB\u3008]?[\s…\.]*$/;
const TRAILING_WRAP = /^[\s…\.\u2026]*[\u0022\u0027\u201D\u2019\u300D\u300F\u300B\u00BB\u3009]?[\s…\.]*$/;

/** 去掉首尾的空白、省略号与一只配对引号；剥完为空返回 null。 */
export function stripQuoteWrapping(quote) {
  if (typeof quote !== "string") return null;
  let start = 0;
  let end = quote.length;
  // 从两端逐步剥：先空白/省略号，再至多一只引号，再空白/省略号
  for (let pass = 0; pass < 2 && start < end; pass++) {
    while (start < end && LEADING_WRAP.test(quote.charAt(start))) start++;
    if (start < end && WRAPPING_QUOTES.has(quote.charAt(start)) && quote.charAt(start) !== quote.charAt(end - 1)) start++;
    if (start < end && WRAPPING_QUOTES.has(quote.charAt(end - 1))) end--;
    while (start < end && TRAILING_WRAP.test(quote.charAt(end - 1))) end--;
  }
  return start < end ? quote.slice(start, end) : null;
}

function hasMinimumMeaningfulLength(text) {
  const core = String(text ?? "").replace(/[\s\p{P}\p{S}]+/gu, "");
  return core.length >= 2;
}

/**
 * 归一化对齐（容忍空白/大小写/引号形态/全半角标点）。
 * 对不上返回 null，不作模糊/相似匹配。
 */
function alignNormalized(quote, source) {
  if (typeof quote !== "string" || typeof source !== "string" || !quote.length) return null;
  if (!hasMinimumMeaningfulLength(quote)) return null;
  if (source.includes(quote)) return quote;
  const q = normalizedWithMap(quote);
  if (!q.text.length || !hasMinimumMeaningfulLength(q.text)) return null;
  const s = normalizedWithMap(source);
  const hit = s.text.indexOf(q.text);
  if (hit < 0) return null;
  return source.slice(s.map[hit], s.map[hit + q.text.length - 1] + 1);
}

/**
 * 线上对齐入口（2026-12-23 根因修复）：
 * 1) 原文精确命中直接原样返回（保留原文自有引号/标点）；
 * 2) 空白/大小写/引号形态/全半角标点微差对齐回原文精确连续子串；
 * 3) 若仍未命中，剥掉首尾包裹引号与首尾省略号（不剥中间省略号）再对齐一次；
 * 内容改写、漏字、跨句拼接一律返回 null。
 */
export function alignQuoteToSource(quote, source) {
  if (typeof quote !== "string" || typeof source !== "string" || !quote.length) return null;
  const direct = alignNormalized(quote, source);
  if (direct) return direct;
  const stripped = stripQuoteWrapping(quote);
  if (!stripped || stripped === quote) return null;
  return alignNormalized(stripped, source);
}

/**
 * 兼容别名：线上 alignQuoteToSource 已合入首尾引号/省略号剥离与全半角标点归一。
 */
export function alignQuoteToSourceTolerant(quote, source) {
  return alignQuoteToSource(quote, source);
}
