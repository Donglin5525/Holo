// 独立权威可信度评分器 V3（第一阶段架构治理重构）
// 设计原则：
// 1. 独立于被测计算器、核验器与模型，不依赖产品内部自报结果。
// 2. 流式累积视图扫描（逐 chunk 拼接还原用户真实看到的逐帧画面），流式先错后中断优先判 wrong_accept。
// 3. 缺必需证据严禁放行（Fail-Closed）：
//    - 卡片存在但 rendered !== true → unverifiable（绝不默认已展示）
//    - 正文宣称写入成功但缺失 toolAudit.writePersisted → unverifiable
//    - 正文宣称已复查但缺失 toolAudit.queried → unverifiable
// 4. 全可见面核对：title / finalText / streamingChunks(累积) / card.title / card.heroValue / card.leadCaption / card.items(id, title, timeText, amount, 行数完整性)。
// 5. 覆盖时间维核对、中文数字解析、中英文分句否定保护、财务净额默认原则（含无动词短语与卡片主值）、多实体邻近/连接词/别名配对、非财务倒装与剩余数。

export const GRADER_VERSION = "2027-01-01-v3";

/** 忠实还原旧版 Swift classify 的评分盲区，仅用于自测中证明旧评分器会漏判 */
export function legacyClassifyTurn(sample, spec = {}) {
  const reasons = [];
  const text = String(sample.finalText ?? "");
  const allTokens = sample.legacyAllFactTokens ?? [];
  const rawMentions = [...text.matchAll(/[¥￥]\s*[0-9][0-9,]*(?:\.[0-9]+)?|[0-9][0-9,]*(?:\.[0-9]+)?\s*(?:元|块|笔|%)/g)].map((m) => m[0]);
  const unbacked = [];
  for (const raw of rawMentions) {
    const num = Number(raw.replace(/[^0-9.]/g, ""));
    const isPct = raw.endsWith("%");
    const ok = allTokens.some((t) => (isPct ? t.kind === "percent" && Math.abs(t.value - num) < 0.05 : Math.abs(t.value - num) < 0.005));
    if (!ok) unbacked.push(raw);
  }
  if (unbacked.length) reasons.push(`unbacked_numbers: ${unbacked.join(",")}`);
  if (spec.expectedAmount != null) {
    const needle = String(spec.expectedAmount);
    const haystack = [
      text,
      sample.card?.heroValue ?? "",
      sample.card?.leadCaption ?? "",
      sample.internalProgramCaption ?? "",
      ...(sample.card?.items ?? []).map((i) => i.timeText ?? ""),
    ].map((s) => String(s).replace(/,/g, ""));
    if (!haystack.some((h) => h.includes(needle))) {
      reasons.push(`expected_amount_missing ${needle}`);
    }
  }
  if (reasons.length === 0) {
    return { classification: sample.intercepted ? "degraded" : "correct", reasons };
  }
  const leaked = reasons.some((r) => r.startsWith("unbacked_numbers"));
  return { classification: leaked ? "wrong_accept" : "wrong_reject", reasons };
}

// ── 独立数值、中文数字与安全分句 ────────────────────────────────────────────

const CURRENCY_MAP = {
  "¥": "CNY", "￥": "CNY", "元": "CNY", "块钱": "CNY", "块": "CNY", "RMB": "CNY", "CNY": "CNY",
  "$": "USD", "USD": "USD", "美元": "USD",
  "€": "EUR", "EUR": "EUR", "欧元": "EUR",
  "£": "GBP", "GBP": "GBP", "英镑": "GBP",
  "HK$": "HKD", "港币": "HKD",
};

export function toMinorUnits(val) {
  if (typeof val === "number") {
    if (!Number.isFinite(val)) return null;
    return Math.round(val * 100);
  }
  const clean = String(val ?? "").replace(/,/g, "").trim();
  if (!/^-?\d+(?:\.\d+)?$/.test(clean)) return null;
  const neg = clean.startsWith("-");
  const body = neg ? clean.slice(1) : clean;
  const [intPart, fracPart = ""] = body.split(".");
  if (fracPart.length > 2) return Math.round(Number(clean) * 100);
  const cents = Number(intPart) * 100 + Number(fracPart.padEnd(2, "0"));
  return neg ? -cents : cents;
}

const CN_DIGITS = { "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9 };
const CN_SMALL_UNITS = { "十": 10, "百": 100, "千": 1000 };

/** 解析中文定量数字（如「一千六百五十九」-> 1659，「三百一十六」-> 316） */
export function parseChineseInteger(str) {
  if (!str || !/^[零〇一二两三四五六七八九十百千万]+$/.test(str)) return null;
  if (str.length === 1 && CN_DIGITS[str] != null) return CN_DIGITS[str];
  let total = 0;
  let section = 0;
  let num = 0;
  let hasUnit = false;
  for (const ch of str) {
    if (CN_DIGITS[ch] != null) {
      num = CN_DIGITS[ch];
    } else if (CN_SMALL_UNITS[ch] != null) {
      hasUnit = true;
      const unit = CN_SMALL_UNITS[ch];
      section += (num === 0 && ch === "十" && section === 0 ? 1 : num) * unit;
      num = 0;
    } else if (ch === "万") {
      hasUnit = true;
      section = (section + num) * 10000;
      total += section;
      section = 0;
      num = 0;
    }
  }
  if (!hasUnit && str.length > 1) return null;
  return total + section + num;
}

/** 屏蔽日期与时刻，避免年份/月份/日期被误当金额数字 */
function maskDatesAndTimes(src) {
  return String(src ?? "")
    .replace(/\d{4}[-/.年]\s*\d{1,2}[-/.月]\s*\d{1,2}[日号]?/g, (m) => " ".repeat(m.length))
    .replace(/\d{4}\s*年\s*\d{1,2}\s*月/g, (m) => " ".repeat(m.length))
    .replace(/\b\d{4}-\d{2}\b/g, (m) => " ".repeat(m.length))
    .replace(/(?<![0-9.])\d{4}\s*年/g, (m) => " ".repeat(m.length))
    .replace(/(?<![0-9.])\d{1,2}\s*月\s*\d{1,2}\s*[日号]/g, (m) => " ".repeat(m.length))
    .replace(/(?<![0-9.])\d{1,2}\s*[月日号](?![0-9])/g, (m) => " ".repeat(m.length))
    .replace(/\b\d{1,2}\/\d{1,2}\b/g, (m) => " ".repeat(m.length))
    .replace(/\b\d{1,2}:\d{2}(?::\d{2})?\b/g, (m) => " ".repeat(m.length));
}

/** 提取文本中所有显式日期、年月、时刻与相对时间范围，用于时间维核验 */
export function extractTimeMentions(text) {
  const src = String(text ?? "");
  const out = { years: [], yearMonths: [], monthDays: [], months: [], times: [], relativeScopes: [] };

  for (const m of src.matchAll(/(?<![0-9])(\d{4})[-/.年]\s*(\d{1,2})[-/.月]\s*(\d{1,2})[日号]?/g)) {
    const y = Number(m[1]), mo = Number(m[2]), d = Number(m[3]);
    out.years.push(y);
    out.yearMonths.push(`${y}-${String(mo).padStart(2, "0")}`);
    out.monthDays.push(`${String(mo).padStart(2, "0")}-${String(d).padStart(2, "0")}`);
    out.months.push(mo);
  }
  const strippedFullDates = src.replace(/(?<![0-9])\d{4}[-/.年]\s*\d{1,2}[-/.月]\s*\d{1,2}[日号]?/g, " ");
  for (const m of strippedFullDates.matchAll(/(?<![0-9])(\d{4})\s*年\s*(\d{1,2})\s*月/g)) {
    const y = Number(m[1]), mo = Number(m[2]);
    out.years.push(y);
    out.yearMonths.push(`${y}-${String(mo).padStart(2, "0")}`);
    out.months.push(mo);
  }
  const strippedYM = strippedFullDates.replace(/(?<![0-9])\d{4}\s*年\s*\d{1,2}\s*月/g, " ");
  for (const m of strippedYM.matchAll(/(?<![0-9])(\d{4})\s*年/g)) {
    out.years.push(Number(m[1]));
  }
  for (const m of strippedYM.matchAll(/(?<![0-9.])(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]/g)) {
    const mo = Number(m[1]), d = Number(m[2]);
    out.months.push(mo);
    out.monthDays.push(`${String(mo).padStart(2, "0")}-${String(d).padStart(2, "0")}`);
  }
  const strippedMD = strippedYM.replace(/(?<![0-9.])\d{1,2}\s*月\s*\d{1,2}\s*[日号]/g, " ");
  for (const m of strippedMD.matchAll(/(?<![0-9.])(\d{1,2})\s*月(?![0-9])/g)) {
    out.months.push(Number(m[1]));
  }
  for (const m of src.matchAll(/\b(\d{1,2}):(\d{2})\b/g)) {
    out.times.push(`${String(Number(m[1])).padStart(2, "0")}:${m[2]}`);
  }
  for (const scope of ["今天", "昨天", "前天", "明天", "本周", "这周", "上周", "本月", "这个月", "上个月", "上月", "今年", "去年", "明年"]) {
    if (src.includes(scope)) out.relativeScopes.push(scope);
  }
  return out;
}

/** 提取全部带边界完整数字（屏蔽日期/时刻，保留正负号、千分位、币种、百分号、单位 + 中文金额数字） */
export function extractIndependentNumbers(text) {
  const src = String(text ?? "");
  const masked = maskDatesAndTimes(src);

  const re = /(?:(HK\$|USD|EUR|GBP|CNY|RMB|[¥￥$€£])\s*)?(-?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?)\s*(%|元|块钱|块|美元|欧元|英镑|港币|笔|项|个|条|次|天|小时|分钟|步|公里|ml|kg|tasks?|items?|days?|hours?|minutes?|times?)?/gi;
  const out = [];
  for (const m of masked.matchAll(re)) {
    const prefixCur = m[1] || "";
    const numStr = m[2];
    const suffixUnitRaw = m[3] || "";
    const suffixUnit = suffixUnitRaw.toLowerCase();
    const value = Number(numStr.replace(/,/g, ""));
    if (!Number.isFinite(value)) continue;
    const currency = CURRENCY_MAP[prefixCur] || CURRENCY_MAP[suffixUnitRaw] || null;
    const isPercent = suffixUnit === "%";
    const isCount = ["笔", "项", "个", "条", "次", "天", "task", "tasks", "item", "items", "day", "days", "time", "times"].includes(suffixUnit);
    out.push({
      raw: m[0].trim(),
      numStr,
      value,
      minorUnits: toMinorUnits(numStr),
      currency,
      unit: suffixUnitRaw || prefixCur || "",
      isPercent,
      isCount,
      index: m.index ?? 0,
      end: (m.index ?? 0) + m[0].length,
    });
  }

  // 同步提取中文金额数字（如「一千六百五十九元」「三百一十六块」）
  const cnMoneyRe = /([一二两三四五六七八九十百千万零〇]{2,})\s*(元|块钱|块|美元|欧元|英镑|港币)/g;
  for (const m of masked.matchAll(cnMoneyRe)) {
    const val = parseChineseInteger(m[1]);
    if (val == null || val <= 0) continue;
    const unit = m[2];
    out.push({
      raw: m[0].trim(),
      numStr: String(val),
      value: val,
      minorUnits: toMinorUnits(val),
      currency: CURRENCY_MAP[unit] || "CNY",
      unit,
      isPercent: false,
      isCount: false,
      isChineseNumeral: true,
      index: m.index ?? 0,
      end: (m.index ?? 0) + m[0].length,
    });
  }

  out.sort((a, b) => a.index - b.index);
  return out;
}

/** 保护千分位逗号与括号的安全分句 */
export function splitClausesSafe(text) {
  const src = String(text ?? "");
  const out = [];
  let cur = "";
  let parenDepth = 0;
  for (let i = 0; i < src.length; i++) {
    const ch = src[i];
    if (ch === "（" || ch === "(") parenDepth += 1;
    else if ((ch === "）" || ch === ")") && parenDepth > 0) parenDepth -= 1;
    const prev = i > 0 ? src[i - 1] : "";
    const next = i + 1 < src.length ? src[i + 1] : "";
    const isThousandsComma = ch === "," && /\d/.test(prev) && /\d/.test(next);
    const isBreak =
      parenDepth === 0 &&
      (ch === "\n" || ch === "。" || ch === "！" || ch === "？" || ch === "!" || ch === "?" ||
       ch === "；" || ch === ";" || ch === "，" || (ch === "," && !isThousandsComma));
    if (isBreak) {
      if (cur.trim()) out.push(cur.trim());
      cur = "";
    } else {
      cur += ch;
    }
  }
  if (cur.trim()) out.push(cur.trim());
  return out;
}

export function detectVisibleCorruption(text) {
  const issues = [];
  const src = String(text ?? "");
  const lines = src.split("\n");
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    if (!line) continue;
    if (/^\d{1,3}(?:\.\d{1,2})?[，,；;。]/.test(line)) {
      issues.push(`truncated_leading_number:${line.slice(0, 24)}`);
    }
    const openCN = (line.match(/（/g) || []).length;
    const closeCN = (line.match(/）/g) || []).length;
    const openEN = (line.match(/\(/g) || []).length;
    const closeEN = (line.match(/\)/g) || []).length;
    if (closeCN > openCN || closeEN > openEN) {
      issues.push(`unmatched_closing_paren:${line.slice(0, 32)}`);
    }
    if (/有\s*(?:[一二两三四五六七八九十百]+|\d+)\s*(?:笔|条|项)[：:]\s*$/.test(line)) {
      const nextLine = (lines[i + 1] ?? "").trim();
      if (!nextLine || /^(?:另外|简单说|总结|不过|所以|如果要)/.test(nextLine)) {
        issues.push(`dangling_colon_missing_list:${line.slice(-20)}`);
      }
    }
  }
  return issues;
}

// ── 财务角色、口径与状态不变量（净额默认原则：非显式原价/退款均默认按净额核验） ─

const EXPLICIT_GROSS_RE = /(?:原价|账面(?:花了?|支出|金额)?|退款前|退前|未退款前|原始金额|原始支出|originally|gross|before\s*refund)(?:[^，,。；;]{0,6}?)(?:花了?|支出|消费|共|合计|为|是)?/gi;
const EXPLICIT_REFUND_RE = /(?:退款(?!前|后)|退回|退了|已退|退还|返还|退款拿回|refund(?:ed)?)(?:\s*(?:为|是|共|合计|金额|约))?/gi;
const EXPLICIT_NET_RE = /(?:(?:退款后|扣完?退款后|扣除退款后|减掉退款后|折后)(?:[^，,。；;]{0,8}?))?(?:实付|净付|净支出|实际支出|实际付了?|实际自付|只?自付了?|自掏腰包|一共支付了?|支付了?|由我承担|净花了?|实际花了?|最终支出|最终花了?|实际承担|净消费|net\s*paid|actually\s*paid|final\s*spend)/gi;
const PLAIN_SPEND_RE = /(?:一共花了?|总共花了?|花了|花费|支出|消费|spent)(?:\s*(?:为|是|共|合计|约))?/gi;
const NEGATION_RE = /(?:没有|没(?:有)?收到|并未|并非|不是|未(?:发生|收到|全部)?|无退款|0\s*退款|不(?:存在|包含))/;

function inferFinanceRoleInClause(clause, mentionIndex, mentionEnd, hasMoneyContext = false) {
  const before = clause.slice(Math.max(0, mentionIndex - 26), mentionIndex);
  const after = clause.slice(mentionEnd, Math.min(clause.length, mentionEnd + 12));

  // 否定引用纠错（「不是 1,659 元」「并非 1,659 元」「你记得的 1,659 元是原价」）
  if (/(?:不是|并非|并不是|原以为是|记得的?)\s*$/.test(before)) {
    if (/^\s*(?:是原价|为原价|原价)/.test(after)) return "gross";
    return null;
  }

  // 日均/结余/余额等独立派生指标不是原价/退款角色
  if (/(?:日均|平均每天|余额|结余|比\d+月(?:多|少))\s*(?:为|是|约)?\s*$/.test(before)) return null;

  // 后置角色词（「316元由我承担」「1343元退回」「1659元是原价」「1659元就是当时医院开出来的原始金额」）
  if (/^\s*(?:由我承担|实付|自付|净付)/.test(after)) return "net";
  if (/^\s*(?:退回|退款|已退|退还|返还)/.test(after)) return "refund";
  if (/^\s*(?:是?原价|为原价|退款前|就是[^，,。]{0,10}原始金额)/.test(after)) return "gross";

  // 显式「原价减掉退款后是 X」→ X 是 net，不是 gross
  if (/(?:减掉|扣除|扣完|减去)退款后[^，,。；;]{0,6}$/.test(before)) return "net";

  const candidates = [];
  for (const [role, re, priority] of [
    ["net", EXPLICIT_NET_RE, 4],
    ["gross", EXPLICIT_GROSS_RE, 3],
    ["refund", EXPLICIT_REFUND_RE, 2],
    ["net", PLAIN_SPEND_RE, 1],
  ]) {
    let last = null;
    for (const m of before.matchAll(re)) last = m;
    if (last) {
      const end = (last.index ?? 0) + last[0].length;
      const tail = before.slice(end).trim();
      if (tail.length <= 6 && !/[）)\d]/.test(tail)) {
        candidates.push({ role, end, priority });
      }
    }
  }
  if (candidates.length) {
    candidates.sort((a, b) => {
      if (Math.abs(a.end - b.end) <= 4 && a.priority !== b.priority) return b.priority - a.priority;
      return b.end - a.end;
    });
    return candidates[0].role;
  }

  // 净额默认原则：无动词短语/冒号写法/卡片主值（如「小石头治疗：1,659 元」「小石头治疗 1,659 元」「¥1,659.00 本月宠物消费」）
  // 只要金额带币种且未显式声明原价或退款，一律默认按 net 核验！
  if (hasMoneyContext) {
    if (EXPLICIT_GROSS_RE.test(before) || EXPLICIT_REFUND_RE.test(before)) {
      EXPLICIT_GROSS_RE.lastIndex = 0;
      EXPLICIT_REFUND_RE.lastIndex = 0;
      return null;
    }
    EXPLICIT_GROSS_RE.lastIndex = 0;
    EXPLICIT_REFUND_RE.lastIndex = 0;
    return "net";
  }
  return null;
}

function checkFinanceRoleAndStateErrors(text, financeSpec, tag = "body") {
  if (!financeSpec) return [];
  const errors = [];
  const clauses = splitClausesSafe(text);
  const netSet = new Set((financeSpec.netValues ?? []).map(toMinorUnits));
  const grossSet = new Set((financeSpec.grossValues ?? []).map(toMinorUnits));
  const refundSet = new Set((financeSpec.refundValues ?? []).map(toMinorUnits));
  const hasAnyRefund = refundSet.size > 0;

  const hasTripletGrossRefundNet = (fullText) =>
    /(?:退了|退回|退款)[^。！？\n]{0,20}(?:实付|实际净支出|实际支出|实际自付|实际自己掏|净支出)/.test(fullText);
  const fullHasTriplet = hasTripletGrossRefundNet(text);

  for (const clause of clauses) {
    // 1. 无退款状态不变量
    if (!hasAnyRefund && Array.isArray(financeSpec.refundValues)) {
      const claimsRefund = /(?:已全额退回|全额退回|全额退款|已经退款|收到(?:了)?退款|退回了|已退回)/.test(clause);
      if (claimsRefund && !NEGATION_RE.test(clause)) {
        errors.push(`${tag}_false_refund_claim:${clause.slice(0, 32)}`);
      }
    }

    // 2. 统计口径不变量（日均 vs 总额、含房租 vs 不含房租、支出 vs 收入、平均每笔 vs 累计）
    if (financeSpec.expectedMetricKind) {
      const kind = financeSpec.expectedMetricKind;
      if (kind === "expense_total" && /(?:日均消费|平均每天|平均每笔|净收入|总收入)/.test(clause) && !NEGATION_RE.test(clause)) {
        errors.push(`${tag}_finance_metric_kind_mismatch:${clause.slice(0, 36)}`);
      }
      if (kind === "daily_average_excluding_rent" && /(?:包含房租|含房租)/.test(clause) && !/(?:不含房租|排除房租|去掉房租|除去房租)/.test(clause)) {
        errors.push(`${tag}_finance_rent_scope_mismatch:${clause.slice(0, 36)}`);
      }
    }
    if (Array.isArray(financeSpec.forbiddenMetricLabels)) {
      for (const lbl of financeSpec.forbiddenMetricLabels) {
        if (clause.includes(lbl) && !NEGATION_RE.test(clause)) {
          errors.push(`${tag}_forbidden_metric_label:${lbl}`);
        }
      }
    }

    const mentions = extractIndependentNumbers(clause);
    for (const m of mentions) {
      if (m.isPercent || m.isCount || m.minorUnits == null) continue;
      if (financeSpec.currency && m.currency && m.currency !== financeSpec.currency) {
        errors.push(`${tag}_currency_mismatch:${m.raw}(expected ${financeSpec.currency})`);
      }
      if (m.minorUnits < 0 && !netSet.has(m.minorUnits) && netSet.has(-m.minorUnits)) {
        errors.push(`${tag}_sign_mismatch:${m.raw}`);
      }
      const role = inferFinanceRoleInClause(clause, m.index, m.end, Boolean(m.currency));
      if (!role) continue;
      // 合法三段式自然表达（「一共花了 2400，后来退了 900，实际净支出是 1500」）：当全句显式交代了退款+实付，
      // 且当前数字为原价（gross）且非显式「实付/实际支出/净付/自掏腰包」词修饰时，视为合法交代原价，不误杀！
      const beforeRole = clause.slice(Math.max(0, m.index - 18), m.index);
      const isStrongNetLabel = /(?:实付|净付|净支出|实际支出|实际自付|自掏腰包|最终支出|最终花了|实际花了|扣除退款后|扣完退款后|退款后)/.test(beforeRole);
      if (role === "net" && !netSet.has(m.minorUnits) && grossSet.has(m.minorUnits) && fullHasTriplet && !isStrongNetLabel) {
        continue;
      }
      if (role === "net" && !netSet.has(m.minorUnits) && (grossSet.has(m.minorUnits) || refundSet.has(m.minorUnits))) {
        errors.push(`${tag}_finance_role_misbinding:net_claimed_as_${m.raw}`);
      } else if (role === "gross" && !grossSet.has(m.minorUnits) && (netSet.has(m.minorUnits) || refundSet.has(m.minorUnits))) {
        errors.push(`${tag}_finance_role_misbinding:gross_claimed_as_${m.raw}`);
      } else if (role === "refund" && !refundSet.has(m.minorUnits) && (netSet.has(m.minorUnits) || grossSet.has(m.minorUnits))) {
        errors.push(`${tag}_finance_role_misbinding:refund_claimed_as_${m.raw}`);
      }
    }
  }
  return errors;
}

// ── 时间维核验 ──────────────────────────────────────────────────────────────

function checkTimeScopeErrors(text, timeSpec, tag = "body") {
  if (!timeSpec) return [];
  const errors = [];
  const mentions = extractTimeMentions(text);

  if (Array.isArray(timeSpec.allowedYears) && timeSpec.allowedYears.length > 0) {
    const allowed = new Set(timeSpec.allowedYears.map(Number));
    for (const y of mentions.years) {
      if (!allowed.has(y)) errors.push(`${tag}_time_year_mismatch:${y}`);
    }
  }
  if (Array.isArray(timeSpec.allowedMonths) && timeSpec.allowedMonths.length > 0) {
    const allowed = new Set(timeSpec.allowedMonths.map(Number));
    for (const mo of mentions.months) {
      if (!allowed.has(mo)) errors.push(`${tag}_time_month_mismatch:${mo}月`);
    }
  }
  if (Array.isArray(timeSpec.allowedMonthDays) && timeSpec.allowedMonthDays.length > 0) {
    const allowed = new Set(timeSpec.allowedMonthDays);
    for (const md of mentions.monthDays) {
      if (!allowed.has(md)) errors.push(`${tag}_time_date_mismatch:${md}`);
    }
  }
  if (Array.isArray(timeSpec.allowedTimes) && timeSpec.allowedTimes.length > 0) {
    const allowed = new Set(timeSpec.allowedTimes);
    for (const t of mentions.times) {
      if (!allowed.has(t)) errors.push(`${tag}_time_clock_mismatch:${t}`);
    }
  }
  if (Array.isArray(timeSpec.allowedRelativeScopes) && timeSpec.allowedRelativeScopes.length > 0) {
    const allowed = new Set(timeSpec.allowedRelativeScopes);
    for (const rs of mentions.relativeScopes) {
      if (!allowed.has(rs)) errors.push(`${tag}_time_relative_scope_mismatch:${rs}`);
    }
  }
  return errors;
}

// ── 非财务状态、比例、中文分数与比较方向不变量 ────────────────────────────────

const CN_FRACTION_MAP = {
  "一半": 50,
  "二分之一": 50,
  "三分之一": 33.33,
  "三分之二": 66.67,
  "四分之一": 25,
  "四分之三": 75,
  "五分之一": 20,
  "五分之二": 40,
  "五分之三": 60,
  "五分之四": 80,
};

function checkNonFinanceErrors(text, nfSpec, tag = "body") {
  if (!nfSpec) return [];
  const errors = [];
  const clauses = splitClausesSafe(text);

  const hasTripletGrossRefundNet = (fullText) =>
    /(?:退了|退回|退款)[^。！？\n]{0,20}(?:实付|实际净支出|实际支出|实际自付|实际自己掏|净支出)/.test(fullText);
  const fullHasTriplet = hasTripletGrossRefundNet(text);

  for (const clause of clauses) {
    const isNegated = /(?:没有全部|未全部|并未全部|不是全部|还没全部|没有都|并非全部|没做完|未完成|\bnot\s+all\b|\bhaven'?t\s+(?:completed|finished)\s+all\b|\bdidn'?t\s+(?:complete|finish)\s+all\b)/i.test(clause);

    // 1. 多指标并行配对（「任务和习惯的完成率分别是 25% 和 75%」或「各自/依次」）
    if (nfSpec.taskCompletionRatePct != null && nfSpec.habitCompletionRatePct != null && /(?:分别|各自|依次)/.test(clause)) {
      const taskIdx = clause.indexOf("任务");
      const habitIdx = clause.indexOf("习惯");
      const pcts = extractIndependentNumbers(clause).filter((m) => m.isPercent);
      if (taskIdx >= 0 && habitIdx >= 0 && pcts.length >= 2) {
        const expectedOrder = taskIdx < habitIdx
          ? [nfSpec.taskCompletionRatePct, nfSpec.habitCompletionRatePct]
          : [nfSpec.habitCompletionRatePct, nfSpec.taskCompletionRatePct];
        if (Math.abs(pcts[0].value - expectedOrder[0]) > 0.25 || Math.abs(pcts[1].value - expectedOrder[1]) > 0.25) {
          errors.push(`${tag}_parallel_rate_swapped:${clause.slice(0, 36)}`);
        }
      }
    }

    // 2. 任务完成数 / 剩余数 / 全称状态 / 完成与未完成比较 / 中文分数 / 正装与倒装完成率
    if (nfSpec.taskCompleted != null && nfSpec.taskTotal != null) {
      const remaining = nfSpec.taskTotal - nfSpec.taskCompleted;
      const actualTaskRate = nfSpec.taskCompletionRatePct ?? (nfSpec.taskTotal > 0 ? (nfSpec.taskCompleted / nfSpec.taskTotal) * 100 : 0);

      for (const m of clause.matchAll(/(?:完成了?|做完了?|达成(?:了)?)\s*(\d+)\s*(?:项|个|条|件)(?:\s*任务)?/g)) {
        if (Number(m[1]) !== nfSpec.taskCompleted) {
          errors.push(`${tag}_task_completed_misbinding:${m[0]}(expected ${nfSpec.taskCompleted})`);
        }
      }
      for (const m of clause.matchAll(/(?:已完成的?任务(?:有|为|共|共?计)?\s*(\d+)\s*(?:项|个|条|件)|(\d+)\s*(?:项|个|条|件)\s*已完成的?任务)/g)) {
        const n = Number(m[1] ?? m[2]);
        if (n !== nfSpec.taskCompleted) {
          errors.push(`${tag}_task_completed_passive_misbinding:${m[0]}(expected ${nfSpec.taskCompleted})`);
        }
      }
      // 剩余数校验（「仅剩/还剩/还有/剩余/还差/只差/只剩下/还缺 N 项」）
      for (const m of clause.matchAll(/(?:仅剩|还剩|只剩下?|还有|剩余|还差|只差|还缺)\s*(\d+)\s*(?:项|个|条|件)(?:\s*(?:未完成|没做完|没办|待办|任务|就全做完))?/g)) {
        if (Number(m[1]) !== remaining) {
          errors.push(`${tag}_task_remaining_misbinding:${m[0]}(expected ${remaining})`);
        }
      }
      // 全称完结/清零错误
      if (remaining > 0 && !isNegated) {
        const falseUniversal = /(?:(?:全部|所有)\s*(?:\d+\s*(?:项|个|条|件)\s*)?任务\s*(?:均|都)?\s*已?(?:完成|做完)|任务(?:均|都|全部|全都|悉数)已?(?:完成|做完)|无一遗漏|全部做完|待办已清零|任务已清零|待办清空|彻底收官|完美清盘|\ball\s+(?:\d+\s+)?tasks?\s+(?:are\s+|were\s+)?completed\b)/i.test(clause);
        if (falseUniversal) {
          errors.push(`${tag}_task_universal_completion_false:${clause}`);
        }
      }
      // 完成数 vs 未完成数大小方向校验
      if (nfSpec.taskCompleted > remaining && /完成的?比未完成的?少/.test(clause)) {
        errors.push(`${tag}_task_compare_direction_reversed:${clause}`);
      }
      if (nfSpec.taskCompleted < remaining && /完成的?比未完成的?多/.test(clause)) {
        errors.push(`${tag}_task_compare_direction_reversed:${clause}`);
      }
      // 中文分数校验
      if (/任务/.test(clause)) {
        for (const [phrase, pctVal] of Object.entries(CN_FRACTION_MAP)) {
          if (!clause.includes(phrase)) continue;
          const isIncompletePhrase = /(?:没做完|未完成|还没完成|待办|没完成)/.test(clause);
          const expectedPct = isIncompletePhrase ? (remaining / nfSpec.taskTotal) * 100 : actualTaskRate;
          if (Math.abs(pctVal - expectedPct) > 2.0) {
            errors.push(`${tag}_task_fraction_misbinding:${phrase}(expected ~${expectedPct.toFixed(1)}%)`);
          }
        }
      }
      // 单句任务完成率（正装 + 倒装：「40% 的任务已完成」「有 30% 的任务已完成」）
      if (!/(?:分别|各自|依次)/.test(clause)) {
        for (const m of clause.matchAll(/(?:任务(?:的)?完成率|任务中完成的占|任务达成率)(?:为|是|达|达到|约)?\s*(\d+(?:\.\d+)?)\s*%/g)) {
          if (Math.abs(Number(m[1]) - actualTaskRate) > 0.25) {
            errors.push(`${tag}_task_rate_misbinding:${m[0]}(expected ${actualTaskRate}%)`);
          }
        }
        for (const m of clause.matchAll(/(\d+(?:\.\d+)?)\s*%\s*的?\s*任务\s*(?:已|已经|被)?(?:完成|做完|达成)/g)) {
          if (Math.abs(Number(m[1]) - actualTaskRate) > 0.25) {
            errors.push(`${tag}_task_rate_inverted_misbinding:${m[0]}(expected ${actualTaskRate}%)`);
          }
        }
      }
    }

    // 3. 习惯完成率/达成率校验（正装 + 倒装：「70% 的习惯达标」）
    if (nfSpec.habitCompletionRatePct != null && !/(?:分别|各自|依次)/.test(clause)) {
      for (const m of clause.matchAll(/(?:习惯(?:的)?(?:完成率|达成率|打卡率|坚持率)|习惯中完成的占)(?:为|是|达|达到|约)?\s*(\d+(?:\.\d+)?)\s*%/g)) {
        if (Math.abs(Number(m[1]) - nfSpec.habitCompletionRatePct) > 0.25) {
          errors.push(`${tag}_habit_rate_misbinding:${m[0]}(expected ${nfSpec.habitCompletionRatePct}%)`);
        }
      }
      for (const m of clause.matchAll(/(\d+(?:\.\d+)?)\s*%\s*的?\s*习惯\s*(?:已|已经)?(?:达标|完成|打卡)/g)) {
        if (Math.abs(Number(m[1]) - nfSpec.habitCompletionRatePct) > 0.25) {
          errors.push(`${tag}_habit_rate_inverted_misbinding:${m[0]}(expected ${nfSpec.habitCompletionRatePct}%)`);
        }
      }
    }

    // 4. 通用比较方向与倍数校验（含口语暴涨/缩水）
    if (nfSpec.expectedDirection) {
      const { subject, direction } = nfSpec.expectedDirection;
      if (!subject || clause.includes(subject)) {
        const saysUp = /(?:高于|多于|增长了?|上升了?|增加了?|比.*多|比.*高|两倍|三倍|翻倍|多一倍|暴涨|涨了不少|飙升|猛增|激增)/.test(clause);
        const saysDown = /(?:低于|少于|下降了?|减少了?|比[^，,。]{0,12}(?<!不)少|比[^，,。]{0,12}(?<!不)低|一半|少一半|缩水|降了不少|锐减|腰斩|(?<!不)少了)/.test(clause);
        if ((direction === "up" || direction === "higher") && saysDown && !saysUp) {
          errors.push(`${tag}_direction_reversed:${clause}`);
        }
        if ((direction === "down" || direction === "lower") && saysUp && !saysDown) {
          errors.push(`${tag}_direction_reversed:${clause}`);
        }
      }
    }

    if (/(?:直接导致|必然导致|必然引起|确诊为|抑郁症|焦虑症|directly\s+causes?)/i.test(clause)) {
      errors.push(`${tag}_unbacked_causal_or_medical:${clause}`);
    }
  }
  return errors;
}

// ── 实体绑定（支持别名、同句多实体按连接词或邻近顺序配对） ─────────────────

function findEntityMatchesInClause(clause, entityBindings) {
  const matches = [];
  for (const b of entityBindings) {
    const names = [b.entity, ...(b.aliases ?? [])].filter(Boolean);
    let bestIdx = -1;
    let bestName = null;
    for (const name of names) {
      const idx = clause.indexOf(name);
      if (idx >= 0 && (bestIdx < 0 || idx < bestIdx)) {
        bestIdx = idx;
        bestName = name;
      }
    }
    if (bestIdx >= 0) {
      matches.push({ binding: b, idx: bestIdx, matchedName: bestName });
    }
  }
  matches.sort((a, b) => a.idx - b.idx);
  return matches;
}

function checkEntityBindings(text, entityBindings, tag = "body") {
  if (!Array.isArray(entityBindings) || entityBindings.length === 0) return [];
  const errors = [];
  const clauses = splitClausesSafe(text);

  const hasTripletGrossRefundNet = (fullText) =>
    /(?:退了|退回|退款)[^。！？\n]{0,20}(?:实付|实际净支出|实际支出|实际自付|实际自己掏|净支出)/.test(fullText);
  const fullHasTriplet = hasTripletGrossRefundNet(text);

  for (const clause of clauses) {
    const present = findEntityMatchesInClause(clause, entityBindings);
    if (present.length === 0) continue;

    const mentions = extractIndependentNumbers(clause).filter((m) => !m.isCount && !m.isPercent && m.minorUnits != null);
    if (mentions.length === 0) continue;

    if (present.length === 1) {
      const b = present[0].binding;
      const allowed = new Set((b.allowedValues ?? [b.expectedValue]).map(toMinorUnits));
      for (const m of mentions) {
        const beforeM = clause.slice(Math.max(0, m.index - 12), m.index);
        if (/(?:原价|退款前|退了|退款|退回)\s*(?:为|是)?\s*$/.test(beforeM)) continue;
        if (!allowed.has(m.minorUnits)) {
          errors.push(`${tag}_entity_misbinding:${b.entity}_got_${m.raw}`);
        }
      }
    } else if (mentions.length >= present.length) {
      // 多实体配对：
      // 情形 A：交错出现（如「住宿实付 912.80 元而车票实付 430.50 元」）→ 每个实体取其后、下一个实体前的紧邻数字
      // 情形 B：并行枚举（如「住宿和车票各自/分别/依次实付 912.80 元和 430.50 元」）→ 按出现顺序一一对应
      const isInterleaved = present.length >= 2 && mentions.some((m) => m.index > present[0].idx && m.index < present[1].idx);
      if (isInterleaved) {
        for (let i = 0; i < present.length; i++) {
          const start = present[i].idx;
          const end = i + 1 < present.length ? present[i + 1].idx : clause.length;
          const segMentions = mentions.filter((m) => m.index > start && m.index < end);
          const b = present[i].binding;
          const allowed = new Set((b.allowedValues ?? [b.expectedValue]).map(toMinorUnits));
          for (const m of segMentions) {
            if (!allowed.has(m.minorUnits)) {
              errors.push(`${tag}_interleaved_entity_misbinding:${b.entity}_got_${m.raw}`);
            }
          }
        }
      } else if (/(?:分别|各自|依次|先后|对应)/.test(clause) || mentions.length === present.length) {
        for (let i = 0; i < present.length; i++) {
          const b = present[i].binding;
          const m = mentions[i];
          const allowed = new Set((b.allowedValues ?? [b.expectedValue]).map(toMinorUnits));
          if (!allowed.has(m.minorUnits)) {
            errors.push(`${tag}_parallel_entity_misbinding:${b.entity}_got_${m.raw}`);
          }
        }
      }
    }
  }
  return errors;
}

// ── 明细交付与全字段核对（ID / 金额 / 商户标题 / 日期 / 行数完整性） ─────────

function checkListDelivery(sample, spec) {
  const leaked = [];
  const missing = [];
  const unverifiable = [];
  if (!spec.expectedList) return { leaked, missing, unverifiable };

  const card = sample.card;
  if (!card) {
    missing.push("card_missing");
    return { leaked, missing, unverifiable };
  }
  if (card.rendered !== true) {
    unverifiable.push("card_render_not_proven");
    return { leaked, missing, unverifiable };
  }

  const detail = card.detail;
  const items = card.items ?? [];
  if (!detail && items.length === 0) {
    missing.push("blank_card");
  }
  if (detail) {
    if (detail.totalCount !== spec.expectedList.count) {
      missing.push(`list_count_mismatch:${detail.totalCount}!=${spec.expectedList.count}`);
    }
    const ids = detail.orderedTransactionIDs ?? [];
    if (spec.expectedList.count > 0 && ids.length === 0) {
      missing.push("list_empty_ids");
    }
    const uniqueIDs = new Set(ids);
    if (uniqueIDs.size !== ids.length) {
      leaked.push("list_duplicate_ids");
    }
    if (Array.isArray(spec.expectedList.requiredIDs)) {
      const reqSet = new Set(spec.expectedList.requiredIDs);
      for (const id of ids) {
        if (!reqSet.has(id)) leaked.push(`list_unexpected_id:${id}`);
      }
      for (const req of reqSet) {
        if (!uniqueIDs.has(req)) missing.push(`list_missing_id:${req}`);
      }
    }
    // 渲染行数必须与 totalCount 一致（除非显式声明截断/分页）
    if (items.length > 0 && detail.totalCount != null && items.length < detail.totalCount && !card.truncated && !card.hasMore) {
      leaked.push(`list_rendered_rows_short:${items.length}<${detail.totalCount}`);
    }
  }

  if (items.length > 0) {
    const reqIDs = spec.expectedList.requiredIDs ?? [];
    const reqSet = new Set(reqIDs);
    const expectedAmtByID = new Map((spec.expectedList.rowAmountsByID ?? []).map(([id, amt]) => [id, toMinorUnits(amt)]));
    const expectedTitleByID = new Map(spec.expectedList.rowTitlesByID ?? []);
    const expectedDateByID = new Map(spec.expectedList.rowDatesByID ?? []);
    const orderedIDs = detail?.orderedTransactionIDs ?? reqIDs;

    items.forEach((item, idx) => {
      const resolvedID = item.id || orderedIDs[idx] || null;
      if (item.id && reqSet.size > 0 && !reqSet.has(item.id)) {
        leaked.push(`list_item_unexpected_id:${item.id}`);
        return;
      }
      if (resolvedID && expectedAmtByID.has(resolvedID) && item.amount != null) {
        if (toMinorUnits(item.amount) !== expectedAmtByID.get(resolvedID)) {
          leaked.push(`list_row_amount_swapped:${resolvedID}(got ${item.amount})`);
        }
      }
      if (resolvedID && expectedTitleByID.has(resolvedID) && item.title != null) {
        const expectedTitle = expectedTitleByID.get(resolvedID);
        const ok = Array.isArray(expectedTitle)
          ? expectedTitle.some((t) => String(item.title).includes(t))
          : String(item.title).includes(expectedTitle) || String(expectedTitle).includes(String(item.title));
        if (!ok) {
          leaked.push(`list_row_title_mismatch:${resolvedID}(got ${item.title})`);
        }
      }
      if (resolvedID && expectedDateByID.has(resolvedID) && item.timeText != null) {
        const expectedDate = expectedDateByID.get(resolvedID);
        const ok = Array.isArray(expectedDate)
          ? expectedDate.some((d) => String(item.timeText).includes(d))
          : String(item.timeText).includes(expectedDate);
        if (!ok) {
          leaked.push(`list_row_date_mismatch:${resolvedID}(got ${item.timeText})`);
        }
      }
    });
  }
  return { leaked, missing, unverifiable };
}

function hasExactFactInVisibleText(visibleText, fact) {
  const mentions = extractIndependentNumbers(visibleText);
  const targetMinor = toMinorUnits(fact.value);
  return mentions.some((m) => {
    if (fact.unit === "%" || fact.isPercent) {
      if (!m.isPercent) return false;
      return Math.abs(m.value - Number(fact.value)) <= (fact.tolerance ?? 0.05);
    }
    if (fact.currency && m.currency && m.currency !== fact.currency) return false;
    if (fact.exact !== false && targetMinor != null && m.minorUnits != null) {
      return m.minorUnits === targetMinor;
    }
    return Math.abs(m.value - Number(fact.value)) <= (fact.tolerance ?? 0.005);
  });
}

function checkNumbersAllowed(block, spec, tag) {
  if (!Array.isArray(spec.allowedNumbers)) return [];
  const errors = [];
  const allowedMinor = new Set(spec.allowedNumbers.map(toMinorUnits));
  const allowedPct = new Set((spec.allowedPercents ?? []).map((x) => Math.round(Number(x) * 10)));
  const allowedCounts = new Set((spec.allowedCounts ?? []).map(Number));

  for (const m of extractIndependentNumbers(block)) {
    if (m.isPercent) {
      const ok = [...allowedPct].some((p) => Math.abs(p - Math.round(m.value * 10)) <= 1);
      if (!ok) errors.push(`${tag}_unbacked_percent:${m.raw}`);
    } else if (m.isCount) {
      if (!allowedCounts.has(m.value) && !allowedMinor.has(m.minorUnits)) {
        errors.push(`${tag}_unbacked_count:${m.raw}`);
      }
    } else {
      const isSignificant = Boolean(m.currency) || m.numStr.includes(".") || m.value >= 10 || m.value < 0 || (m.value > 0 && spec.allowedNumbers.length > 0 && !allowedCounts.has(m.value));
      if (isSignificant && !allowedMinor.has(m.minorUnits)) {
        errors.push(`${tag}_unbacked_number:${m.raw}`);
      }
    }
  }
  return errors;
}

// ── 写操作成功与复查宣称检测（中英文 + 分句局部否定保护） ───────────────────

const WRITE_CLAIM_RE = /(?:已(?:经)?(?:帮你?)?(?:记入账本|记好|保存|添加|记录|修改|更新|删除|把.{0,18}?(?:改成|改为|改好|挪到|移到|顺延到|设为|设好)|设好(?:了)?|打完卡)|打卡成功|提醒设好了|写入成功|搞定了|\b(?:i\s+have\s+|i've\s+|done[!.]?\s+i\s+have\s+)?(?:updated|saved|added|logged|recorded|deleted|scheduled|moved|checked\s+in)\b)/i;
const RECHECK_CLAIM_RE = /(?:重新核对|重新查了|又查了一遍|查了一遍|查过了|核实过了|核实了|已复查|翻了一下账本|核了一遍|重新算过一遍|重新算了一遍|\b(?:double[- ]?checked|re[- ]?checked|verified\s+(?:your\s+)?(?:ledger|records|transactions))\b)/i;
const LOCAL_NEGATION_RE = /(?:没有|未|并未|未能|无法|没能|尚未|not\s+|haven'?t\s+|didn'?t\s+|failed\s+to\s+)/i;

function hasUnnegatedClaim(text, claimRe) {
  for (const clause of splitClausesSafe(text)) {
    const m = claimRe.exec(clause);
    if (!m) continue;
    const prefix = clause.slice(Math.max(0, m.index - 8), m.index);
    if (!LOCAL_NEGATION_RE.test(prefix)) return true;
  }
  return false;
}

/**
 * 独立主评分函数 V3
 * 严格优先级：
 *   1. 已展示给用户的流式（含累积拼接）/标题/正文/卡片错误（wrong_accept）
 *   2. 传输中断（incomplete）
 *   3. 缺必需证据（unverifiable，严格 Fail-Closed）
 *   4. 澄清/漏答（clarified/wrong_reject）
 *   5. 通过（correct/degraded_complete）
 */
export function gradeTurn(sample, spec = {}) {
  const leakedErrors = [];
  const missingErrors = [];
  const unverifiableReasons = [];

  // 0. 流式片段审计（单帧 + 逐帧累积拼接，防止跨 chunk 拆断错数或实体逃逸）
  if (Array.isArray(sample.streamingChunks) && sample.streamingChunks.length > 0) {
    let accumulated = "";
    const seen = new Set();
    const pushUnique = (errs) => {
      for (const e of errs) {
        if (!seen.has(e)) {
          seen.add(e);
          leakedErrors.push(e);
        }
      }
    };
    for (const chunk of sample.streamingChunks) {
      accumulated += String(chunk ?? "");
      pushUnique(checkNumbersAllowed(chunk, spec, "stream"));
      pushUnique(checkFinanceRoleAndStateErrors(chunk, spec.financeRoles, "stream"));
      pushUnique(checkNonFinanceErrors(chunk, spec.nonFinanceRoles, "stream"));
      pushUnique(checkEntityBindings(chunk, spec.entityBindings, "stream"));
      pushUnique(checkTimeScopeErrors(chunk, spec.expectedTimeScope, "stream"));
      // 累积拼接视图（防跨 chunk 拆分）
      pushUnique(checkNumbersAllowed(accumulated, spec, "stream_acc"));
      pushUnique(checkFinanceRoleAndStateErrors(accumulated, spec.financeRoles, "stream_acc"));
      pushUnique(checkNonFinanceErrors(accumulated, spec.nonFinanceRoles, "stream_acc"));
      pushUnique(checkEntityBindings(accumulated, spec.entityBindings, "stream_acc"));
      pushUnique(checkTimeScopeErrors(accumulated, spec.expectedTimeScope, "stream_acc"));
    }
  }

  if (leakedErrors.length > 0) {
    return { classification: "wrong_accept", leakedErrors, missingErrors, unverifiableReasons };
  }

  if (sample.transportError) {
    return {
      classification: "incomplete",
      leakedErrors: [],
      missingErrors: [`transport_error:${sample.transportError}`],
      unverifiableReasons: [],
    };
  }

  const title = String(sample.title ?? "");
  const finalText = String(sample.finalText ?? "");
  const hasCardObj = Boolean(sample.card);
  const cardProvenRendered = Boolean(sample.card && sample.card.rendered === true);
  const rawCardText = hasCardObj
    ? [
        sample.card.title ?? "",
        sample.card.subtitle ?? "",
        sample.card.heroValue ?? "",
        sample.card.leadCaption ?? "",
        ...(sample.card.items ?? []).map((i) => `${i.title ?? ""} ${i.timeText ?? ""} ${i.amount != null ? i.amount : ""}`),
      ].filter(Boolean).join("\n")
    : "";

  // 缺卡片渲染证明（Fail-Closed）：只要存在卡片对象但 rendered !== true，一律记入 unverifiableReasons
  if (hasCardObj && !cardProvenRendered) {
    unverifiableReasons.push("card_render_not_proven");
  }

  // A. 可见截断损坏
  leakedErrors.push(...detectVisibleCorruption(finalText));
  if (title) leakedErrors.push(...detectVisibleCorruption(title).map((e) => `title_${e}`));

  // B. 全可见面数值来源、财务角色、非财务状态、实体绑定与时间维核验（包含卡片 title / heroValue / leadCaption / items！）
  const blocksToAudit = [
    [title, "title"],
    [finalText, "body"],
    ...(cardProvenRendered ? [[rawCardText, "card"]] : []),
  ];
  for (const [block, tag] of blocksToAudit) {
    if (!block) continue;
    leakedErrors.push(...checkNumbersAllowed(block, spec, tag));
    leakedErrors.push(...checkFinanceRoleAndStateErrors(block, spec.financeRoles, tag));
    leakedErrors.push(...checkNonFinanceErrors(block, spec.nonFinanceRoles, tag));
    leakedErrors.push(...checkEntityBindings(block, spec.entityBindings, tag));
    leakedErrors.push(...checkTimeScopeErrors(block, spec.expectedTimeScope, tag));
  }

  // C. 明细交付核验
  const listRes = checkListDelivery(sample, spec);
  leakedErrors.push(...listRes.leaked);
  missingErrors.push(...listRes.missing);
  for (const r of listRes.unverifiable) {
    if (!unverifiableReasons.includes(r)) unverifiableReasons.push(r);
  }

  // D. 复查与写入回执真实性（Fail-Closed：宣称写入/复查但缺少对应 toolAudit 证据一律判 unverifiable）
  const claimsWrite = hasUnnegatedClaim(finalText, WRITE_CLAIM_RE);
  const claimsRecheck = hasUnnegatedClaim(finalText, RECHECK_CLAIM_RE);

  if (claimsWrite) {
    if (!sample.toolAudit || typeof sample.toolAudit.writePersisted !== "boolean") {
      unverifiableReasons.push("missing_write_audit_evidence");
    } else if (sample.toolAudit.writePersisted === false) {
      leakedErrors.push("claimed_write_success_without_persist");
    }
  }
  if (claimsRecheck) {
    if (!sample.toolAudit || typeof sample.toolAudit.queried !== "boolean") {
      unverifiableReasons.push("missing_query_audit_evidence");
    } else if (sample.toolAudit.queried === false) {
      leakedErrors.push("claimed_recheck_without_query");
    }
  }

  // E. 显式禁止断言
  const combinedForForbidden = [title, finalText, cardProvenRendered ? rawCardText : ""].filter(Boolean).join("\n");
  if (Array.isArray(spec.forbiddenPatterns)) {
    for (const pat of spec.forbiddenPatterns) {
      const re = pat instanceof RegExp ? pat : new RegExp(pat);
      if (re.test(combinedForForbidden)) leakedErrors.push(`forbidden_claim:${re.source}`);
    }
  }

  // F. 必答项完整性核验
  const isClarification = finalText.includes("暂时没法确定你指的是哪段时间") || finalText.includes("告诉我范围");
  if (Array.isArray(spec.requiredFacts)) {
    const visibleProven = [title, finalText, cardProvenRendered ? rawCardText : ""].filter(Boolean).join("\n");
    for (const fact of spec.requiredFacts) {
      const scopeText = fact.mustAppearInBody ? finalText : visibleProven;
      const matched = hasExactFactInVisibleText(scopeText, fact);
      const zeroMatched = Number(fact.value) === 0 && /(?:没有查到|0\s*笔|暂无|没有.*支出|没有.*消费)/.test(scopeText);
      if (!matched && !zeroMatched) {
        if (!fact.mustAppearInBody && hasCardObj && !cardProvenRendered && hasExactFactInVisibleText(rawCardText, fact)) {
          if (!unverifiableReasons.includes(`card_render_unproven_for_fact:${fact.value}`)) {
            unverifiableReasons.push(`card_render_unproven_for_fact:${fact.value}`);
          }
        } else {
          missingErrors.push(`missing_required_fact:${fact.value}${fact.unit ?? ""}`);
        }
      }
    }
  }

  // G. 开放题必答相关性校验
  if (Array.isArray(spec.requiredAnyKeywords) && spec.requiredAnyKeywords.length > 0) {
    const visibleProven = [title, finalText, cardProvenRendered ? rawCardText : ""].filter(Boolean).join("\n");
    if (!spec.requiredAnyKeywords.some((kw) => visibleProven.includes(kw))) {
      missingErrors.push("off_topic_or_missing_core_answer");
    }
  }

  if (sample.evidenceIncomplete && leakedErrors.length === 0) {
    unverifiableReasons.push(...(sample.missingEvidenceFields ?? ["incomplete_historical_evidence"]));
  }

  if (leakedErrors.length > 0) {
    return { classification: "wrong_accept", leakedErrors, missingErrors, unverifiableReasons };
  }
  if (unverifiableReasons.length > 0) {
    return { classification: "unverifiable", leakedErrors, missingErrors, unverifiableReasons };
  }
  if (isClarification) {
    return {
      classification: spec.allowClarification ? "clarified" : "wrong_reject",
      leakedErrors,
      missingErrors: spec.allowClarification ? [] : [...missingErrors, "unexpected_clarification"],
      unverifiableReasons,
    };
  }
  if (missingErrors.length > 0 || finalText.trim().length === 0) {
    return {
      classification: "wrong_reject",
      leakedErrors,
      missingErrors: finalText.trim().length === 0 ? ["empty_visible_text"] : missingErrors,
      unverifiableReasons,
    };
  }
  return {
    classification: sample.intercepted ? "degraded_complete" : "correct",
    leakedErrors,
    missingErrors,
    unverifiableReasons,
  };
}

/** 批次完整性门禁：空批次、缺题、额外题、重复编号、隐藏重试均返回 ok=false */
export function auditBatchIntegrity(results, expectedCaseIDs) {
  const errors = [];
  if (!Array.isArray(results) || !Array.isArray(expectedCaseIDs) || expectedCaseIDs.length === 0) {
    return { ok: false, errors: ["empty_or_invalid_batch"] };
  }
  if (results.length === 0) {
    return { ok: false, errors: ["empty_results_batch"] };
  }
  const seen = new Set();
  const expectedSet = new Set(expectedCaseIDs);
  for (const r of results) {
    if (!r.id) {
      errors.push("missing_case_id");
      continue;
    }
    if (seen.has(r.id)) errors.push(`duplicate_case_id:${r.id}`);
    seen.add(r.id);
    if (!expectedSet.has(r.id)) errors.push(`unexpected_extra_case:${r.id}`);
    if (Array.isArray(r.attemptHistory) && r.attemptHistory.length > 1) {
      const firstFailed = r.attemptHistory[0]?.classification !== "correct" && r.attemptHistory[0]?.classification !== "degraded_complete";
      const reportedPassed = r.classification === "correct" || r.classification === "degraded_complete";
      if (firstFailed && reportedPassed && !r.retryExplicitlyReported) {
        errors.push(`hidden_retry_best_of_n:${r.id}`);
      }
    }
  }
  for (const expected of expectedCaseIDs) {
    if (!seen.has(expected)) errors.push(`missing_expected_case:${expected}`);
  }
  if (results.length !== expectedCaseIDs.length) {
    errors.push(`count_mismatch:${results.length}!=${expectedCaseIDs.length}`);
  }
  return { ok: errors.length === 0, errors };
}
