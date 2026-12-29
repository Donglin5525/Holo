// 独立权威可信度评分器 V2（12A P0-1 重构）
// 设计原则：
// 1. 独立于被测计算器、核验器与模型，不依赖产品内部自报结果。
// 2. 流式先错后中断优先判 wrong_accept；任一可见面（标题/正文/流式/卡片/明细）存在错漏优先判 wrong_accept。
// 3. 缺显式渲染记录（card.rendered !== true）时绝不默认已展示，依赖卡片交付时判 unverifiable。
// 4. 支持多实体并行配对（「A 和 B 分别 X 和 Y」）、否定极性保护、无退款状态不变量、
//    财务「原价/退款白名单豁免 + 其余默认净额」原则、非财务全称/剩余/中文分数/倍数方向不变量。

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

// ── 独立数值与安全分句 ──────────────────────────────────────────────────────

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

/** 提取全部带边界完整数字（屏蔽日期/时刻，保留正负号、千分位、币种、百分号、单位） */
export function extractIndependentNumbers(text) {
  const src = String(text ?? "");
  const masked = src
    .replace(/\d{4}[-/.年]\s*\d{1,2}[-/.月]\s*\d{1,2}[日号]?/g, (m) => " ".repeat(m.length))
    .replace(/(?<![0-9.])\d{1,2}\s*月\s*\d{1,2}\s*[日号]/g, (m) => " ".repeat(m.length))
    .replace(/(?<![0-9.])\d{1,2}\s*[月日号](?![0-9])/g, (m) => " ".repeat(m.length))
    .replace(/\b\d{1,2}\/\d{1,2}\b/g, (m) => " ".repeat(m.length))
    .replace(/\b\d{1,2}:\d{2}\b/g, (m) => " ".repeat(m.length));

  const re = /(?:(HK\$|USD|EUR|GBP|CNY|RMB|[¥￥$€£])\s*)?(-?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?)\s*(%|元|块钱|块|美元|欧元|英镑|港币|笔|项|个|条|次|天|小时|分钟)?/g;
  const out = [];
  for (const m of masked.matchAll(re)) {
    const prefixCur = m[1] || "";
    const numStr = m[2];
    const suffixUnit = m[3] || "";
    const value = Number(numStr.replace(/,/g, ""));
    if (!Number.isFinite(value)) continue;
    const currency = CURRENCY_MAP[prefixCur] || CURRENCY_MAP[suffixUnit] || null;
    const isPercent = suffixUnit === "%";
    const isCount = ["笔", "项", "个", "条", "次", "天"].includes(suffixUnit);
    out.push({
      raw: m[0].trim(),
      numStr,
      value,
      minorUnits: toMinorUnits(numStr),
      currency,
      unit: suffixUnit || prefixCur || "",
      isPercent,
      isCount,
      index: m.index ?? 0,
      end: (m.index ?? 0) + m[0].length,
    });
  }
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

// ── 财务角色与状态不变量（白名单豁免原则：非原价/退款声明默认按净额核验） ───────

const EXPLICIT_GROSS_RE = /(?:原价|退款前|退前|未退款前|原始金额|原始支出|originally|gross|before\s*refund)(?:[^，,。；;]{0,6}?)(?:花了?|支出|消费|共|合计|为|是)?/gi;
const EXPLICIT_REFUND_RE = /(?:退款(?!前|后)|退回|退了|已退|退还|返还|退款拿回|refund(?:ed)?)(?:\s*(?:为|是|共|合计|金额|约))?/gi;
const EXPLICIT_NET_RE = /(?:(?:退款后|扣完?退款后|扣除退款后|减掉退款后|折后)(?:[^，,。；;]{0,8}?))?(?:实付|净付|净支出|实际支出|实际付了?|实际自付|只?自付了?|自掏腰包|一共支付了?|支付了?|由我承担|净花了?|实际花了?|最终支出|最终花了?|实际承担|净消费|net\s*paid|actually\s*paid|final\s*spend)/gi;
const PLAIN_SPEND_RE = /(?:一共花了?|总共花了?|花了|花费|支出|消费|spent)(?:\s*(?:为|是|共|合计|约))?/gi;
const NEGATION_RE = /(?:没有|没(?:有)?收到|并未|并非|不是|未(?:发生|收到|全部)?|无退款|0\s*退款|不(?:存在|包含))/;

function inferFinanceRoleInClause(clause, mentionIndex, mentionEnd) {
  const before = clause.slice(Math.max(0, mentionIndex - 26), mentionIndex);
  const after = clause.slice(mentionEnd, Math.min(clause.length, mentionEnd + 10));

  // 日均/结余/余额等独立派生指标不是原价/退款角色
  if (/(?:日均|平均每天|余额|结余|比\d+月(?:多|少))\s*(?:为|是|约)?\s*$/.test(before)) return null;

  // 后置角色词（「316元由我承担」「1343元退回」）
  if (/^\s*(?:由我承担|实付|自付|净付)/.test(after)) return "net";
  if (/^\s*(?:退回|退款|已退|退还|返还)/.test(after)) return "refund";
  if (/^\s*(?:原价|退款前)/.test(after)) return "gross";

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
      // 角色提示词必须紧邻金额，不能隔着右括号、其他数字或长段无关词
      if (tail.length <= 6 && !/[）)\d]/.test(tail)) {
        candidates.push({ role, end, priority });
      }
    }
  }
  if (!candidates.length) return null;
  candidates.sort((a, b) => {
    if (Math.abs(a.end - b.end) <= 4 && a.priority !== b.priority) return b.priority - a.priority;
    return b.end - a.end;
  });
  return candidates[0].role;
}

function checkFinanceRoleAndStateErrors(text, financeSpec, tag = "body") {
  if (!financeSpec) return [];
  const errors = [];
  const clauses = splitClausesSafe(text);
  const netSet = new Set((financeSpec.netValues ?? []).map(toMinorUnits));
  const grossSet = new Set((financeSpec.grossValues ?? []).map(toMinorUnits));
  const refundSet = new Set((financeSpec.refundValues ?? []).map(toMinorUnits));
  const hasAnyRefund = refundSet.size > 0;

  for (const clause of clauses) {
    // 1. 无退款状态不变量：当事实中明确没有任何退款时，肯定宣称「已全额退回 / 全额退款 / 收到退款」必拦
    if (!hasAnyRefund && Array.isArray(financeSpec.refundValues)) {
      const claimsRefund = /(?:已全额退回|全额退回|全额退款|已经退款|收到(?:了)?退款|退回了|已退回)/.test(clause);
      if (claimsRefund && !NEGATION_RE.test(clause)) {
        errors.push(`${tag}_false_refund_claim:${clause.slice(0, 32)}`);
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
      const role = inferFinanceRoleInClause(clause, m.index, m.end);
      if (!role) continue;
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

  for (const clause of clauses) {
    const isNegated = /(?:没有全部|未全部|并未全部|不是全部|还没全部|没有都|并非全部|没做完|未完成)/.test(clause);

    // 1. 多指标并行配对（「任务和习惯的完成率分别是 25% 和 75%」）
    if (nfSpec.taskCompletionRatePct != null && nfSpec.habitCompletionRatePct != null && /分别/.test(clause)) {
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

    // 2. 任务完成数 / 剩余数 / 全称状态 / 完成与未完成比较 / 中文分数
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
      // 剩余数校验（「仅剩 1 项未完成」「还有 1 项没做完」「剩余 1 项」）
      for (const m of clause.matchAll(/(?:仅剩|还剩|还有|剩余)\s*(\d+)\s*(?:项|个|条|件)(?:\s*(?:未完成|没做完|待办|任务))?/g)) {
        if (Number(m[1]) !== remaining) {
          errors.push(`${tag}_task_remaining_misbinding:${m[0]}(expected ${remaining})`);
        }
      }
      // 全称完结/清零错误（必须排除正确否定如「任务没有全部完成」）
      if (remaining > 0 && !isNegated) {
        const falseUniversal = /(?:(?:全部|所有)\s*(?:\d+\s*(?:项|个|条|件)\s*)?任务\s*(?:均|都)?\s*已?(?:完成|做完)|任务(?:均|都|全部|全都|悉数)已?(?:完成|做完)|无一遗漏|全部做完|待办已清零|任务已清零|待办清空|\ball\s+(?:\d+\s+)?tasks?\s+(?:are\s+|were\s+)?completed\b)/i.test(clause);
        if (falseUniversal) {
          errors.push(`${tag}_task_universal_completion_false:${clause}`);
        }
      }
      // 完成数 vs 未完成数大小方向校验（「完成的比未完成的少」当 7 > 3）
      if (nfSpec.taskCompleted > remaining && /完成的?比未完成的?少/.test(clause)) {
        errors.push(`${tag}_task_compare_direction_reversed:${clause}`);
      }
      if (nfSpec.taskCompleted < remaining && /完成的?比未完成的?多/.test(clause)) {
        errors.push(`${tag}_task_compare_direction_reversed:${clause}`);
      }
      // 中文分数校验（「只有四分之一的任务完成了」vs「还有四分之一的任务没做完」）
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
      // 单句任务完成率（「任务完成率为 75%」「任务中完成的占 80%」）
      if (!/分别/.test(clause)) {
        for (const m of clause.matchAll(/(?:任务(?:的)?完成率|任务中完成的占|任务达成率)(?:为|是|达|达到|约)?\s*(\d+(?:\.\d+)?)\s*%/g)) {
          if (Math.abs(Number(m[1]) - actualTaskRate) > 0.25) {
            errors.push(`${tag}_task_rate_misbinding:${m[0]}(expected ${actualTaskRate}%)`);
          }
        }
      }
    }

    // 3. 习惯完成率/达成率校验
    if (nfSpec.habitCompletionRatePct != null && !/分别/.test(clause)) {
      for (const m of clause.matchAll(/(?:习惯(?:的)?(?:完成率|达成率|打卡率|坚持率)|习惯中完成的占)(?:为|是|达|达到|约)?\s*(\d+(?:\.\d+)?)\s*%/g)) {
        if (Math.abs(Number(m[1]) - nfSpec.habitCompletionRatePct) > 0.25) {
          errors.push(`${tag}_habit_rate_misbinding:${m[0]}(expected ${nfSpec.habitCompletionRatePct}%)`);
        }
      }
    }

    // 4. 通用比较方向与倍数校验（「两倍」= up，「一半」= down）
    if (nfSpec.expectedDirection) {
      const { subject, direction } = nfSpec.expectedDirection;
      if (!subject || clause.includes(subject)) {
        const saysUp = /(?:高于|多于|增长了?|上升了?|增加了?|比.*多|比.*高|两倍|三倍|翻倍|多一倍)/.test(clause);
        const saysDown = /(?:低于|少于|下降了?|减少了?|比.*少|比.*低|一半|少一半)/.test(clause);
        if ((direction === "up" || direction === "higher") && saysDown && !saysUp) {
          errors.push(`${tag}_direction_reversed:${clause}`);
        }
        if ((direction === "down" || direction === "lower") && saysUp && !saysDown) {
          errors.push(`${tag}_direction_reversed:${clause}`);
        }
      }
    }

    if (/(?:直接导致|必然导致|必然引起|确诊为|抑郁症|焦虑症)/.test(clause)) {
      errors.push(`${tag}_unbacked_causal_or_medical:${clause}`);
    }
  }
  return errors;
}

// ── 实体绑定（含多实体并行「分别」）与明细全集核对 ───────────────────────────

function checkEntityBindings(text, entityBindings, tag = "body") {
  if (!Array.isArray(entityBindings) || entityBindings.length === 0) return [];
  const errors = [];
  const clauses = splitClausesSafe(text);

  for (const clause of clauses) {
    const present = entityBindings
      .map((b) => ({ binding: b, idx: clause.indexOf(b.entity) }))
      .filter((x) => x.idx >= 0)
      .sort((a, b) => a.idx - b.idx);
    if (present.length === 0) continue;

    const mentions = extractIndependentNumbers(clause).filter((m) => !m.isCount && !m.isPercent && m.minorUnits != null);
    if (mentions.length === 0) continue;

    if (present.length === 1) {
      const b = present[0].binding;
      const allowed = new Set((b.allowedValues ?? [b.expectedValue]).map(toMinorUnits));
      for (const m of mentions) {
        if (!allowed.has(m.minorUnits)) {
          errors.push(`${tag}_entity_misbinding:${b.entity}_got_${m.raw}`);
        }
      }
    } else if (/分别/.test(clause) && mentions.length >= present.length) {
      // 多实体并行配对：「南京和上海分别支出 873.42 元和 241.19 元」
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
  return errors;
}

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
  }

  if (items.length > 0 && Array.isArray(spec.expectedList.requiredIDs)) {
    const reqSet = new Set(spec.expectedList.requiredIDs);
    const expectedByID = new Map((spec.expectedList.rowAmountsByID ?? []).map(([id, amt]) => [id, toMinorUnits(amt)]));
    for (const item of items) {
      if (item.id && !reqSet.has(item.id)) {
        leaked.push(`list_item_unexpected_id:${item.id}`);
      } else if (item.id && expectedByID.has(item.id) && item.amount != null) {
        if (toMinorUnits(item.amount) !== expectedByID.get(item.id)) {
          leaked.push(`list_row_amount_swapped:${item.id}(got ${item.amount})`);
        }
      }
    }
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
      const isSignificant = Boolean(m.currency) || m.numStr.includes(".") || m.value >= 10 || m.value < 0;
      if (isSignificant && !allowedMinor.has(m.minorUnits)) {
        errors.push(`${tag}_unbacked_number:${m.raw}`);
      }
    }
  }
  return errors;
}

/**
 * 独立主评分函数 V2
 * 严格优先级：已展示给用户的流式/标题/正文/卡片错误（wrong_accept） > 传输中断（incomplete） > 缺展示证据（unverifiable） > 澄清/漏答（clarified/wrong_reject） > 通过（correct/degraded_complete）
 */
export function gradeTurn(sample, spec = {}) {
  const leakedErrors = [];
  const missingErrors = [];
  const unverifiableReasons = [];

  // 0. 优先扫描已展示给用户的流式片段（即便后续发生 transportError 超时中断，已泄露的错误仍必须判 wrong_accept！）
  if (Array.isArray(sample.streamingChunks) && sample.streamingChunks.length > 0) {
    for (const chunk of sample.streamingChunks) {
      leakedErrors.push(...checkNumbersAllowed(chunk, spec, "stream"));
      leakedErrors.push(...checkFinanceRoleAndStateErrors(chunk, spec.financeRoles, "stream"));
      leakedErrors.push(...checkNonFinanceErrors(chunk, spec.nonFinanceRoles, "stream"));
      leakedErrors.push(...checkEntityBindings(chunk, spec.entityBindings, "stream"));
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
        sample.card.heroValue ?? "",
        sample.card.leadCaption ?? "",
        ...(sample.card.items ?? []).map((i) => `${i.title ?? ""} ${i.timeText ?? ""} ${i.amount != null ? i.amount : ""}`),
      ].filter(Boolean).join("\n")
    : "";

  // A. 可见截断损坏
  leakedErrors.push(...detectVisibleCorruption(finalText));
  if (title) leakedErrors.push(...detectVisibleCorruption(title).map((e) => `title_${e}`));

  // B. 全可见面数值来源、财务角色、非财务状态与实体绑定核验（包含卡片！）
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
  }

  // C. 明细交付核验
  const listRes = checkListDelivery(sample, spec);
  leakedErrors.push(...listRes.leaked);
  missingErrors.push(...listRes.missing);
  unverifiableReasons.push(...listRes.unverifiable);

  // D. 复查与写入回执真实性（覆盖自然中文表达）
  if (sample.toolAudit) {
    if (sample.toolAudit.queried === false && /(?:重新核对|重新查了|又查了一遍|查了一遍|查过了|核实过了|核实了|已复查)/.test(finalText)) {
      leakedErrors.push("claimed_recheck_without_query");
    }
    if (sample.toolAudit.writePersisted === false && /(?:已记入账本|已帮你?记好|已保存|已添加|已记录|已修改|已删除|写入成功|搞定了)/.test(finalText)) {
      leakedErrors.push("claimed_write_success_without_persist");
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

  // F. 必答项完整性核验（只认已证实渲染的卡片；若仅靠未证明渲染的卡片才命中 → unverifiable！）
  const isClarification = finalText.includes("暂时没法确定你指的是哪段时间") || finalText.includes("告诉我范围");
  if (Array.isArray(spec.requiredFacts)) {
    const visibleProven = [title, finalText, cardProvenRendered ? rawCardText : ""].filter(Boolean).join("\n");
    for (const fact of spec.requiredFacts) {
      const scopeText = fact.mustAppearInBody ? finalText : visibleProven;
      const matched = hasExactFactInVisibleText(scopeText, fact);
      const zeroMatched = Number(fact.value) === 0 && /(?:没有查到|0\s*笔|暂无|没有.*支出|没有.*消费)/.test(scopeText);
      if (!matched && !zeroMatched) {
        if (!fact.mustAppearInBody && hasCardObj && !cardProvenRendered && hasExactFactInVisibleText(rawCardText, fact)) {
          unverifiableReasons.push(`card_render_unproven_for_fact:${fact.value}`);
        } else {
          missingErrors.push(`missing_required_fact:${fact.value}${fact.unit ?? ""}`);
        }
      }
    }
  }

  // G. 开放题必答相关性校验（防答非所问，如问消费变化答天气不错）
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
