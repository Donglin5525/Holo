/**
 * 想法语义关联的输出预算策略（2026-12-21 后端深度排查与执行包 A · 3.1/3.2）。
 *
 * 背景：线上 86 次失败全部恰好输出 1,400 token（路由上限）且被折叠成 not_object。
 * 根因是「单次最多 12 个候选 × 每个正向归属要带两段逐字证据」的合法输出本身可能超过固定上限，
 * 输出被截断 → JSON 不完整。做法分两层：
 *   1) 模板层：紧凑输出（无归属只写 ref + 判定；证据选最短可核短句）——见 defaultPrompts；
 *   2) 这里：按候选数有界放宽输出上限，而不是全局放大。
 *
 * 口径：
 * - schema 1（旧协议）行为零变化，沿用路由上限；
 * - schema ≥ 2：上限 = max(路由上限, 固定开销 + 每候选预算 × 候选数)，再被硬顶封住；
 * - 每候选预算按「紧凑输出」的保守估计（中文按 1 字 1 token、JSON 键名与标点按 ASCII 计）留余量。
 * 所有阈值可经 config.thoughtSemanticRelate.outputBudget 注入（env 可调），默认值见 config.js。
 */

/** 保守 token 估计：CJK/全角 1 字 1 token，其余 ASCII 约 4 字符 1 token。仅用于预算与测试，不用于计费。 */
export function estimateTokens(text) {
  let wide = 0;
  let narrow = 0;
  for (const ch of String(text)) {
    // eslint-disable-next-line no-control-regex
    if (/[\u1100-\u115f\u2e80-\ua4cf\uac00-\ud7a3\uf900-\ufaff\ufe30-\ufe4f\uff00-\uff60\uffe0-\uffe6]/.test(ch)) wide += 1;
    else narrow += 1;
  }
  return wide + Math.ceil(narrow / 4);
}

/** 一条「最坏合法」紧凑输出（两段证据都取到建议上限）的估计 token 数 */
export function estimateWorstCaseDecisionTokens({ schemaVersion, quoteChars, representativeQuoteChars }) {
  const compactKeys = schemaVersion >= 3 ? "fits_category" : "same_thread";
  const item = {
    candidateRef: "c11",
    relation: compactKeys,
    quote: "字".repeat(quoteChars),
    rangeUTF16: [120, 120 + quoteChars],
    representativeRef: "definition",
    representativeQuote: "字".repeat(representativeQuoteChars),
    ...(schemaVersion < 3 ? { sharedSubject: "字".repeat(20) } : {}),
  };
  return estimateTokens(JSON.stringify(item)) + 1; // +1 逗号
}

/**
 * 解析本次请求实际使用的输出上限。
 * @returns {{ maxTokens: number, source: "route" | "candidate_scaled" | "hard_cap" }}
 */
export function resolveRelateMaxTokens({ routeMaxTokens, candidateCount, schemaVersion, budget }) {
  const base = Number.isFinite(routeMaxTokens) && routeMaxTokens > 0 ? routeMaxTokens : 512;
  if (schemaVersion < 2 || !budget) return { maxTokens: base, source: "route" };
  const scaled = Math.ceil(budget.overheadTokens + budget.perCandidateTokens * Math.max(candidateCount, 1));
  if (scaled <= base) return { maxTokens: base, source: "route" };
  if (scaled >= budget.hardCapTokens) return { maxTokens: budget.hardCapTokens, source: "hard_cap" };
  return { maxTokens: scaled, source: "candidate_scaled" };
}

/** 候选规模分桶（日志/事件用，受控枚举） */
export function candidateCountBucket(count) {
  if (count <= 3) return "1-3";
  if (count <= 6) return "4-6";
  if (count <= 9) return "7-9";
  return "10-12";
}
