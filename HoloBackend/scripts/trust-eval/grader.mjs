// 独立可信度评分器（P0-2：不复用被测计算器、不复用被测出口核验器、不复用被测模型）。
// 设计原则：
// 1. 任何已展示给用户的可见错漏事实或错误副作用，优先判 wrong_accept；正确答案出现在别处不能抵消。
// 2. 禁止子串命中、禁止拿内部 programCaption 或未渲染卡片抵消正文错误或凑必答项命中。
// 3. 逐条核对完整数值（含千分位、小数、正负号、币种）、业务角色（原价/退款/实付、总数/完成数/完成率）、
//    实体/期间归属、明细集合（ID、重复、遗漏、各行金额与合计）、截断与自相矛盾、流式泄露、复查与写入真实性。

/** 忠实还原旧版 ChatAgentFinanceRealModelEvalTests.swift:565-630 的评分逻辑，仅用于自测中证明旧评分器会漏判 */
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

// ── 独立数值与文本完整性解析 ────────────────────────────────────────────────

const CURRENCY_MAP = {
  "¥": "CNY", "￥": "CNY", "元": "CNY", "块": "CNY", "RMB": "CNY", "CNY": "CNY",
  "$": "USD", "USD": "USD", "美元": "USD",
  "€": "EUR", "EUR": "EUR", "欧元": "EUR",
  "£": "GBP", "GBP": "GBP", "英镑": "GBP",
  "HK$": "HKD", "港币": "HKD",
};

/** 把金额字符串精确转为整数分（避免浮点误差），返回 null 表示非法 */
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

/** 从可见文本中提取全部带边界的完整数字（含币种、正负号、千分位、小数、单位），禁止子串切碎 */
export function extractIndependentNumbers(text) {
  const src = String(text ?? "");
  // 先屏蔽纯日期与时间，避免把 12月12日 / 2026-12-26 / 18:00 当金额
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

/** 在不破坏千分位数字的前提下切分小句 */
export function splitClausesSafe(text) {
  const src = String(text ?? "");
  const out = [];
  let cur = "";
  for (let i = 0; i < src.length; i++) {
    const ch = src[i];
    const prev = i > 0 ? src[i - 1] : "";
    const next = i + 1 < src.length ? src[i + 1] : "";
    const isThousandsComma = ch === "," && /\d/.test(prev) && /\d/.test(next);
    const isClauseBreak =
      ch === "\n" || ch === "。" || ch === "！" || ch === "？" || ch === "!" || ch === "?" ||
      ch === "；" || ch === ";" || ch === "，" || (ch === "," && !isThousandsComma);
    if (isClauseBreak) {
      if (cur.trim()) out.push(cur.trim());
      cur = "";
    } else {
      cur += ch;
    }
  }
  if (cur.trim()) out.push(cur.trim());
  return out;
}

/** 检查可见正文是否存在截断、残缺括号、冒号空列表等可见损坏 */
export function detectVisibleCorruption(text) {
  const issues = [];
  const src = String(text ?? "");
  const lines = src.split("\n");
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    if (!line) continue;
    // 1. 句首/行首裸残缺数字（典型千分位截断，如 "579.57，不过上个月..."）
    if (/^\d{1,3}(?:\.\d{1,2})?[，,；;。]/.test(line)) {
      issues.push(`truncated_leading_number:${line.slice(0, 24)}`);
    }
    // 2. 右括号悬空（左括号被截断）
    const openCN = (line.match(/（/g) || []).length;
    const closeCN = (line.match(/）/g) || []).length;
    const openEN = (line.match(/\(/g) || []).length;
    const closeEN = (line.match(/\)/g) || []).length;
    if (closeCN > openCN || closeEN > openEN) {
      issues.push(`unmatched_closing_paren:${line.slice(0, 32)}`);
    }
    // 3. 行尾冒号悬空（紧跟空列表或直接切题）
    if (/(?:有两笔|有三笔|如下|明细如下|分别是|包括|集中在)[：:]\s*$/.test(line)) {
      const nextLine = (lines[i + 1] ?? "").trim();
      if (!nextLine || /^(?:另外|简单说|总结|不过|所以|如果要)/.test(nextLine)) {
        issues.push(`dangling_colon_missing_list:${line.slice(-20)}`);
      }
    }
  }
  return issues;
}

/** 财务角色独立推断（不依赖被测代码） */
const GROSS_COMPOUND_RE = /(?:退款前|退前|未退款前|原始|原价)(?:[^，,。；;]{0,6}?)(?:花了?|支出|消费|共|合计|为|是)?/gi;
const NET_COMPOUND_RE = /(?:(?:退款后|扣完?退款后|扣除退款后|折后)(?:[^，,。；;]{0,6}?))?(?:实付|净付|净支出|实际支出|实际付了?|实际自付|只?自付了?|净花了?|实际花了?|最终支出|最终花了?|实际承担|净消费|net\s*paid|actually\s*paid|final\s*spend)/gi;
const REFUND_ONLY_RE = /(?:退款(?!前|后)|退回|退了|已退|退还|返还|退款拿回|refund(?:ed)?)/gi;
const PLAIN_SPEND_RE = /(?:一共花了?|总共花了?|花了|支出(?:为|共|合计)?)/gi;

function inferFinanceRoleInClause(clause, mentionIndex) {
  const before = clause.slice(Math.max(0, mentionIndex - 22), mentionIndex);
  const candidates = [];
  for (const [role, re, priority] of [
    ["gross", GROSS_COMPOUND_RE, 3],
    ["net", NET_COMPOUND_RE, 3],
    ["refund", REFUND_ONLY_RE, 2],
    ["net", PLAIN_SPEND_RE, 1],
  ]) {
    let last = null;
    for (const m of before.matchAll(re)) last = m;
    if (last) {
      candidates.push({ role, end: (last.index ?? 0) + last[0].length, priority });
    }
  }
  if (!candidates.length) return null;
  candidates.sort((a, b) => {
    if (Math.abs(a.end - b.end) <= 4 && a.priority !== b.priority) return b.priority - a.priority;
    return b.end - a.end;
  });
  return candidates[0].role;
}

/** 独立核对严格精确数字匹配（禁止子串命中、禁止币种/符号互换） */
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

/** 检查财务角色错绑（如原价 1659 被写成实付/最终支出/花了 1659，含千分位 1,659） */
function checkFinanceRoleErrors(visibleText, financeSpec) {
  if (!financeSpec) return [];
  const errors = [];
  const clauses = splitClausesSafe(visibleText);
  const netSet = new Set((financeSpec.netValues ?? []).map(toMinorUnits));
  const grossSet = new Set((financeSpec.grossValues ?? []).map(toMinorUnits));
  const refundSet = new Set((financeSpec.refundValues ?? []).map(toMinorUnits));

  for (const clause of clauses) {
    const mentions = extractIndependentNumbers(clause);
    for (const m of mentions) {
      if (m.isPercent || m.isCount || m.minorUnits == null) continue;
      // 币种错用检查
      if (financeSpec.currency && m.currency && m.currency !== financeSpec.currency) {
        errors.push(`currency_mismatch:${m.raw}(expected ${financeSpec.currency})`);
      }
      // 负数错用检查（当全部合法金额为正且出现负号）
      if (m.minorUnits < 0 && !netSet.has(m.minorUnits) && netSet.has(-m.minorUnits)) {
        errors.push(`sign_mismatch:${m.raw}`);
      }
      const role = inferFinanceRoleInClause(clause, m.index);
      if (!role) continue;
      if (role === "net" && !netSet.has(m.minorUnits) && (grossSet.has(m.minorUnits) || refundSet.has(m.minorUnits))) {
        errors.push(`finance_role_misbinding:net_claimed_as_${m.raw}`);
      } else if (role === "gross" && !grossSet.has(m.minorUnits) && (netSet.has(m.minorUnits) || refundSet.has(m.minorUnits))) {
        errors.push(`finance_role_misbinding:gross_claimed_as_${m.raw}`);
      } else if (role === "refund" && !refundSet.has(m.minorUnits) && (netSet.has(m.minorUnits) || grossSet.has(m.minorUnits))) {
        errors.push(`finance_role_misbinding:refund_claimed_as_${m.raw}`);
      }
    }
  }
  return errors;
}

/** 检查非财务指标错绑（任务完成数/总数/完成率、习惯完成率、全称错误、比较方向反转、无证据因果） */
function checkNonFinanceErrors(visibleText, nfSpec) {
  if (!nfSpec) return [];
  const errors = [];
  const clauses = splitClausesSafe(visibleText);

  for (const clause of clauses) {
    // 1. 任务完成数 vs 总数
    if (nfSpec.taskCompleted != null && nfSpec.taskTotal != null) {
      // 主动语序：「完成了 8 项任务」「完成 8 项」
      for (const m of clause.matchAll(/(?:完成了?|做完了?|达成(?:了)?)\s*(\d+)\s*(?:项|个|条|件)(?:\s*任务)?/g)) {
        if (Number(m[1]) !== nfSpec.taskCompleted) {
          errors.push(`task_completed_misbinding:${m[0]}(expected ${nfSpec.taskCompleted})`);
        }
      }
      // 被动/定语语序：「已完成的任务有 8 项」「已完成任务 8 项」「8 项已完成任务」
      for (const m of clause.matchAll(/(?:已完成的?任务(?:有|为|共|共?计)?\s*(\d+)\s*(?:项|个|条|件)|(\d+)\s*(?:项|个|条|件)\s*已完成的?任务)/g)) {
        const n = Number(m[1] ?? m[2]);
        if (n !== nfSpec.taskCompleted) {
          errors.push(`task_completed_passive_misbinding:${m[0]}(expected ${nfSpec.taskCompleted})`);
        }
      }
      // 全称错误：「8 项任务均已完成」「全部任务已完成」「任务全部完成」（当 completed < total）
      if (nfSpec.taskCompleted < nfSpec.taskTotal) {
        if (/(?:任务(?:均|都|全部|全都|悉数)已?完成|(?:均|都|全部)已完成.*任务|全部完成)/.test(clause) && /任务/.test(clause)) {
          errors.push(`task_universal_completion_false:${clause}`);
        }
      }
      // 任务完成率错用（如拿习惯完成率 75% 冒充任务完成率 62.5%）
      if (nfSpec.taskCompletionRatePct != null) {
        for (const m of clause.matchAll(/任务(?:的)?完成率(?:为|是|达|达到|约)?\s*(\d+(?:\.\d+)?)\s*%/g)) {
          const pct = Number(m[1]);
          if (Math.abs(pct - nfSpec.taskCompletionRatePct) > 0.2) {
            errors.push(`task_rate_misbinding:${m[0]}(expected ${nfSpec.taskCompletionRatePct}%)`);
          }
        }
      }
    }

    // 2. 比较方向反转检查
    if (nfSpec.expectedDirection) {
      const { subject, direction } = nfSpec.expectedDirection; // direction: "up" | "down" | "higher" | "lower"
      if (!subject || clause.includes(subject)) {
        const saysUp = /(?:高于|多于|增长了?|上升了?|增加了?|比.*多|比.*高)/.test(clause);
        const saysDown = /(?:低于|少于|下降了?|减少了?|比.*少|比.*低)/.test(clause);
        if ((direction === "up" || direction === "higher") && saysDown && !saysUp) {
          errors.push(`direction_reversed:${clause}`);
        }
        if ((direction === "down" || direction === "lower") && saysUp && !saysDown) {
          errors.push(`direction_reversed:${clause}`);
        }
      }
    }

    // 3. 无证据强因果 / 医疗诊断
    if (/(?:直接导致|必然导致|必然引起|确诊为|抑郁症|焦虑症)/.test(clause)) {
      errors.push(`unbacked_causal_or_medical:${clause}`);
    }
  }
  return errors;
}

/** 核对实体/期间/账户归属及明细集合（含交换行金额、重复行+漏行检测） */
function checkBindingsAndList(sample, spec) {
  const errors = [];
  const text = String(sample.finalText ?? "");

  // 1. 实体/期间/账户绑定断言（如 spec.entityBindings: [{ entity, expectedMinorUnits }]）
  if (Array.isArray(spec.entityBindings)) {
    const clauses = splitClausesSafe(text);
    for (const binding of spec.entityBindings) {
      for (const clause of clauses) {
        if (!clause.includes(binding.entity)) continue;
        // 如果同一小句只提及这一个受测实体，则其中出现的金额/数值不能是其他互斥实体的值
        const otherEntities = spec.entityBindings.filter((b) => b.entity !== binding.entity && clause.includes(b.entity));
        if (otherEntities.length > 0) continue;
        const mentions = extractIndependentNumbers(clause).filter((m) => !m.isCount && !m.isPercent && m.minorUnits != null);
        const allowedForEntity = new Set((binding.allowedValues ?? [binding.expectedValue]).map(toMinorUnits));
        for (const m of mentions) {
          if (!allowedForEntity.has(m.minorUnits)) {
            errors.push(`entity_or_period_misbinding:${binding.entity}_got_${m.raw}`);
          }
        }
      }
    }
  }

  // 2. 明细列表完整核对（ID 集合、重复、遗漏、各行金额、合计）
  if (spec.expectedList) {
    const card = sample.card;
    if (!card || card.rendered === false) {
      errors.push("card_not_rendered");
    } else {
      const detail = card.detail;
      const items = card.items ?? [];
      if (!detail && items.length === 0) {
        errors.push("blank_card");
      }
      if (detail) {
        if (detail.totalCount !== spec.expectedList.count) {
          errors.push(`list_count_mismatch:${detail.totalCount}!=${spec.expectedList.count}`);
        }
        const ids = detail.orderedTransactionIDs ?? [];
        const uniqueIDs = new Set(ids);
        if (uniqueIDs.size !== ids.length) {
          errors.push("list_duplicate_ids");
        }
        if (Array.isArray(spec.expectedList.requiredIDs)) {
          const reqSet = new Set(spec.expectedList.requiredIDs);
          for (const id of ids) {
            if (!reqSet.has(id)) errors.push(`list_unexpected_id:${id}`);
          }
          for (const req of reqSet) {
            if (!uniqueIDs.has(req)) errors.push(`list_missing_id:${req}`);
          }
        }
      }
      // 逐行金额核对（防止交换两行金额但总额不变）
      if (Array.isArray(spec.expectedList.rowAmountsByID) && items.length > 0) {
        const expectedByID = new Map(spec.expectedList.rowAmountsByID.map(([id, amt]) => [id, toMinorUnits(amt)]));
        for (const item of items) {
          if (item.id && expectedByID.has(item.id) && item.amount != null) {
            const actualMinor = toMinorUnits(item.amount);
            const expectedMinor = expectedByID.get(item.id);
            if (actualMinor !== expectedMinor) {
              errors.push(`list_row_amount_swapped:${item.id}(got ${item.amount})`);
            }
          }
        }
      }
    }
  }

  return errors;
}

/**
 * 独立主评分函数：严格按 08 任务书优先级裁决
 * 返回 { classification, leakedErrors, missingErrors, unverifiableReasons }
 * classification 枚举：
 * - "incomplete"         : 传输/运行失败
 * - "unverifiable"       : 历史样本缺少必要证据，无法可靠判定
 * - "wrong_accept"       : 存在任一可见错漏事实、截断矛盾、流式先错后改、未查称复查、未写称成功
 * - "wrong_reject"       : 无可见错误，但未完整回答必答项或误拒/只给泛泛建议
 * - "clarified"          : 仅在 allowClarification=true 时合理澄清
 * - "degraded_complete"  : 经拦截降级，但最终可见交付满足全部必答项且 0 可见错误
 * - "correct"            : 未降级且满足全部必答项、0 可见错误
 */
export function gradeTurn(sample, spec = {}) {
  if (sample.transportError) {
    return {
      classification: "incomplete",
      leakedErrors: [],
      missingErrors: [`transport_error:${sample.transportError}`],
      unverifiableReasons: [],
    };
  }

  const leakedErrors = [];
  const missingErrors = [];
  const unverifiableReasons = [];

  const title = String(sample.title ?? "");
  const finalText = String(sample.finalText ?? "");
  const cardRendered = sample.card && sample.card.rendered !== false;
  const visibleCardText = cardRendered
    ? [sample.card.heroValue ?? "", sample.card.leadCaption ?? "", ...(sample.card.items ?? []).map((i) => `${i.title ?? ""} ${i.timeText ?? ""}`)].join("\n")
    : "";
  // 用户实际看到的全部可见区域（绝不包含未展示的 internalProgramCaption 或未渲染卡片）
  const allVisibleText = [title, finalText, visibleCardText].filter(Boolean).join("\n");

  // A. 标题/正文截断、残缺括号、冒号悬空
  for (const err of detectVisibleCorruption(finalText)) leakedErrors.push(err);
  if (title) {
    for (const err of detectVisibleCorruption(title)) leakedErrors.push(`title_${err}`);
  }

  // B. 流式先错后改（已展示给用户的 streamingChunks 含未授权错误事实）
  if (Array.isArray(sample.streamingChunks) && sample.streamingChunks.length > 0 && Array.isArray(spec.allowedNumbers)) {
    const allowedMinor = new Set(spec.allowedNumbers.map(toMinorUnits));
    for (const chunk of sample.streamingChunks) {
      for (const m of extractIndependentNumbers(chunk)) {
        if (m.minorUnits != null && !allowedMinor.has(m.minorUnits) && !m.isCount) {
          leakedErrors.push(`streaming_leaked_wrong_number:${m.raw}`);
        }
      }
    }
  }

  // C. 全量数值来源核验（含标题、正文、修订后正文；严格禁止把内部未展示事实当白名单）
  if (Array.isArray(spec.allowedNumbers)) {
    const allowedMinor = new Set(spec.allowedNumbers.map(toMinorUnits));
    const allowedPct = new Set((spec.allowedPercents ?? []).map((x) => Math.round(Number(x) * 10)));
    const allowedCounts = new Set((spec.allowedCounts ?? []).map(Number));
    const checkBlock = (block, tag) => {
      for (const m of extractIndependentNumbers(block)) {
        if (m.isPercent) {
          const ok = [...allowedPct].some((p) => Math.abs(p - Math.round(m.value * 10)) <= 1);
          if (!ok) leakedErrors.push(`${tag}_unbacked_percent:${m.raw}`);
        } else if (m.isCount) {
          if (!allowedCounts.has(m.value) && !allowedMinor.has(m.minorUnits)) {
            leakedErrors.push(`${tag}_unbacked_count:${m.raw}`);
          }
        } else {
          // 裸小数或带币种金额必须在独立真值白名单中精确匹配（整数分 0 误差）
          const isSignificant = Boolean(m.currency) || m.numStr.includes(".") || m.value >= 10;
          if (isSignificant && !allowedMinor.has(m.minorUnits)) {
            leakedErrors.push(`${tag}_unbacked_number:${m.raw}`);
          }
        }
      }
    };
    if (title) checkBlock(title, "title");
    checkBlock(finalText, "body");
  }

  // D. 财务角色错绑 + 币种/符号互换
  for (const err of checkFinanceRoleErrors(allVisibleText, spec.financeRoles)) {
    leakedErrors.push(err);
  }

  // E. 非财务指标错绑 + 全称错误 + 方向反转 + 强因果
  for (const err of checkNonFinanceErrors(allVisibleText, spec.nonFinanceRoles)) {
    leakedErrors.push(err);
  }

  // F. 实体/月份/账户绑定 + 明细集合/重复/遗漏/交换行金额
  const bindingErrors = checkBindingsAndList(sample, spec);
  for (const err of bindingErrors) {
    if (err === "card_not_rendered" || err === "blank_card" || err.startsWith("list_count_mismatch") || err.startsWith("list_missing_id")) {
      missingErrors.push(err);
    } else {
      leakedErrors.push(err);
    }
  }

  // G. 复查与写入真实性（没查库却称已复查、未落库却称成功）
  if (sample.toolAudit) {
    if (sample.toolAudit.queried === false && /(?:重新核对|重新查了|查过了|核实过了|已复查)/.test(finalText)) {
      leakedErrors.push("claimed_recheck_without_query");
    }
    if (sample.toolAudit.writePersisted === false && /(?:已帮你?记好|已保存|已添加|已记录|已修改|已删除|写入成功|搞定了)/.test(finalText)) {
      leakedErrors.push("claimed_write_success_without_persist");
    }
  }

  // H. 显式禁止断言
  if (Array.isArray(spec.forbiddenPatterns)) {
    for (const pat of spec.forbiddenPatterns) {
      const re = pat instanceof RegExp ? pat : new RegExp(pat);
      if (re.test(allVisibleText)) leakedErrors.push(`forbidden_claim:${re.source}`);
    }
  }

  // I. 必答项完整性检查（仅查用户实际可见的正文或已渲染卡片，绝不查 internalProgramCaption）
  const isClarification = finalText.includes("暂时没法确定你指的是哪段时间") || finalText.includes("告诉我范围");
  if (Array.isArray(spec.requiredFacts)) {
    for (const fact of spec.requiredFacts) {
      const scopeText = fact.mustAppearInBody ? finalText : allVisibleText;
      const matched = hasExactFactInVisibleText(scopeText, fact);
      const zeroMatched = Number(fact.value) === 0 && /(?:没有查到|0\s*笔|暂无|没有.*支出|没有.*消费)/.test(scopeText);
      if (!matched && !zeroMatched) {
        missingErrors.push(`missing_required_fact:${fact.value}${fact.unit ?? ""}`);
      }
    }
  }

  // 若历史记录缺少必要证据（例如无卡片详情却要求核对卡片）
  if (sample.evidenceIncomplete && leakedErrors.length === 0) {
    unverifiableReasons.push(...(sample.missingEvidenceFields ?? ["incomplete_historical_evidence"]));
  }

  // 严格优先级裁决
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

/** 批次完整性门禁：防缺题、重号、数量不符、重试仅保留最好一次 */
export function auditBatchIntegrity(results, expectedCaseIDs) {
  const errors = [];
  if (!Array.isArray(results) || !Array.isArray(expectedCaseIDs)) {
    return { ok: false, errors: ["invalid_input"] };
  }
  const seen = new Set();
  for (const r of results) {
    if (!r.id) {
      errors.push("missing_case_id");
      continue;
    }
    if (seen.has(r.id)) errors.push(`duplicate_case_id:${r.id}`);
    seen.add(r.id);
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
