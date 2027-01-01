// 深度报告 C 方案（2026-11-07 设计 docs/_common/plans/2026-11-07-深度分析C方案正式设计）：
// 数字核对器——从报告文本逐句提取数字/约数（阿拉伯数字含千分位、万/千/k、多/来、
// 中文数字两万/一万八/三成/十二顿），与事实清单的数字白名单核对（±2%、×100 换算、
// 约数区间）。日期/时刻/年份不是统计数字，先剔除。口径与实验 run_bc.mjs 一致，
// 另加中文日期剔除。纯函数、零模型。

const CJK_DATE = /(?:\d{4}|[一二两三四五六七八九十]{1,4})\s*[年月](?:\s*(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*[月日号]?)?/g;
const CJK_SHORT_DATE = /(?<![0-9])(?:\d{1,2}|\b一?[一二两三四五六七八九十]{1,3}\b)\s*[月日号](?![0-9])/g;

/** 把「不是统计数字」的内容先替换掉：日期、时刻、星期序数、英文月份写法 */
export function stripNonStats(text) {
  return String(text)
    .replace(/\d{4}[-/.年]\s*\d{1,2}[-/.月]\s*\d{1,2}日?/g, " ")
    .replace(/\d{4}年/g, " ")
    .replace(/\d{1,2}月\d{1,2}[日号]/g, " ")
    .replace(/\d{1,2}[月日号](?![0-9])/g, " ")
    .replace(/\b\d{1,2}-\d{1,2}\b/g, " ")
    .replace(/\d{1,2}:\d{2}/g, " ")
    .replace(/\b(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.?\s+\d{1,2}\b/gi, " ")
    .replace(/\b\d{1,2}\s+(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\b/gi, " ")
    .replace(/第?\d+\s*(?:周|天前|天后)/g, " ")
    .replace(CJK_DATE, " ")
    .replace(CJK_SHORT_DATE, " ");
}

const CN = { 一: 1, 二: 2, 两: 2, 三: 3, 四: 4, 五: 5, 六: 6, 七: 7, 八: 8, 九: 9 };
const CN_UNITS = { 十: 10, 百: 100, 千: 1000 };

/** 中文数字串 → 数值与最小单位（「一万八」=18000、「三千五」=3500、「六百」=600、「十二」=12） */
function cnToNumber(run) {
  let total = 0;
  let section = 0;
  let num = null;
  let lastUnit = 1;
  let minUnit = 1;
  for (const ch of run) {
    if (ch in CN) num = CN[ch];
    else if (ch === "万") {
      total += (section + (num ?? 0)) * 10000;
      section = 0;
      num = null;
      lastUnit = 10000;
      minUnit = 10000;
    } else if (ch in CN_UNITS) {
      section += (num ?? 1) * CN_UNITS[ch];
      num = null;
      lastUnit = CN_UNITS[ch];
      minUnit = CN_UNITS[ch];
    }
  }
  if (num != null) {
    if (lastUnit >= 10) {
      section += (num * lastUnit) / 10;
      minUnit = lastUnit / 10;
    } else section += num;
  }
  return { value: total + section, minUnit };
}

/** 中文写的数也进核对（≥10 才查，与阿拉伯数字口径一致）：两万、一万八、六百多、三成、十二顿 */
export function extractChineseStats(text) {
  const out = [];
  const t = stripNonStats(text);
  for (const m of t.matchAll(/[一二两三四五六七八九十百千万]+/g)) {
    const run = m[0];
    if (/^[百千万]/.test(run)) continue;
    const after = t.slice(m.index + run.length, m.index + run.length + 3);
    if (/^成/.test(after)) {
      if (/^[一二三四五六七八九]$/.test(run) && !/^成(?:功|立|绩|本|熟|为|年|员|交|长|人|果|就|型|不变)/.test(after)) {
        out.push({ raw: `${run}成`, value: CN[run] * 10, scaled: true });
      }
      continue;
    }
    const { value, minUnit } = cnToNumber(run);
    if (!Number.isFinite(value) || value < 10) continue;
    const approxUp = /^[多余]/.test(after);
    if (!/[百千万]/.test(run)) {
      if (/^[来几]/.test(after)) continue;
      if (!/^[多余]?\s*(?:天|次|笔|顿|支|个|条|周|元|块|小时|分钟|杯|趟|岁|斤|公斤)/.test(after)) continue;
    }
    out.push({
      raw: run + (approxUp ? after[0] : ""),
      value,
      scaled: /[百千万]/.test(run),
      ...(approxUp ? { range: [value, value + minUnit] } : {}),
    });
  }
  return out;
}

/** 阿拉伯数字提取；小数（<10 且带小数位）在 options.decimals 时也提取 */
export function extractStats(text, options = {}) {
  const out = [];
  const re = /(\d{1,3}(?:,\d{3})+|\d+)(\.\d+)?\s*(万|千|[kK](?![a-zA-Z]))?/g;
  const stripped = stripNonStats(text);
  for (const m of stripped.matchAll(re)) {
    let v = Number(m[1].replace(/,/g, "") + (m[2] ?? ""));
    if (m[3] === "万") v *= 10000;
    else if (m[3] === "千" || m[3] === "k" || m[3] === "K") v *= 1000;
    if (!Number.isFinite(v)) continue;
    const afterTail = stripped.slice(m.index + m[0].length, m.index + m[0].length + 2);
    const isPercent = !m[3] && /^\s*%/.test(afterTail);
    if (v < 10 && !isPercent && !(options.decimals && m[2])) continue;
    const tail = stripped.slice(m.index + m[0].length, m.index + m[0].length + 1);
    if (!m[2] && !m[3] && /[多余]/.test(tail)) {
      const unit = 10 ** Math.max((m[1].replace(/,/g, "").match(/0+$/) ?? [""])[0].length, 0);
      out.push({ raw: m[0].trim() + tail, value: v, scaled: false, range: [v, v + Math.max(unit, 1)] });
      continue;
    }
    out.push(isPercent
      ? { raw: m[0].trim(), value: v, scaled: false, isPercent: true }
      : { raw: m[0].trim(), value: v, scaled: Boolean(m[3]) });
  }
  out.push(...extractChineseStats(text));
  return out;
}

export function numberMatchesAllowed(value, allowed) {
  for (const allowedValue of allowed) {
    if (Math.abs(Math.abs(value) - Math.abs(allowedValue)) <= Math.max(0.05, Math.abs(allowedValue) * 0.02)) return true;
    if (Math.abs(value * 100 - allowedValue) <= Math.max(0.05, Math.abs(allowedValue) * 0.02)) return true;
    if (Math.abs(value - allowedValue * 100) <= Math.max(0.05, Math.abs(allowedValue) * 0.02)) return true;
  }
  return false;
}

// 白名单元素两种形态：纯数字（评审脚本等旧用法）或 {value, counted?}（factComputator）
const num = (a) => (typeof a === "number" ? a : a.value);
export function statMatches(stat, allowed) {
  if (stat.range) return allowed.some((a) => Math.abs(num(a)) >= stat.range[0] && Math.abs(num(a)) < stat.range[1]);
  // 计数（三天/5 次）只与计数白名单精确匹配：差 1 就是错，不吃 2% 容差
  if (stat.counted) return allowed.some((a) => typeof a !== "number" && a.counted && Math.abs(stat.value - a.value) < 0.01);
  // 百分比严格核对（容差 <= 0.25 百分点），严禁靠 2% 宽容度让编造的 99% 碰瓷普通数字 100（P0-10 CROSS-032 根治）
  if (stat.isPercent) {
    const hasExplicitPercentPool = allowed.some((a) => typeof a !== "number" && a.isPercent);
    return allowed.some((a) => {
      if (hasExplicitPercentPool && (typeof a === "number" || !a.isPercent)) return false;
      return Math.abs(Math.abs(stat.value) - Math.abs(num(a))) <= 0.25;
    });
  }
  // 只做同量级 ±2% 匹配；刻意不做生产 verifyDelivery 的「×100 百分比桥接」——
  // 白名单本身已同时给出原值与百分数，桥接会让 99999 逃过 1000 的匹配（2026-11-07 实测）
  if (allowed.some((a) => Math.abs(Math.abs(stat.value) - Math.abs(num(a))) <= Math.max(0.05, Math.abs(num(a)) * 0.02))) return true;
  // 「约 1.5 万」这类换单位的约数：放宽到 5%（只对带万/千/k 的约数）
  if (stat.scaled) return allowed.some((a) => Math.abs(stat.value - Math.abs(num(a))) <= Math.abs(num(a)) * 0.05);
  return false;
}

// ── 修复 2（2026-11-07 东林拍板）：个位数计数核对 ─────────────────────────────
// 只核对「数字 + 计数单位」（三天/3 天/两条/五次/两周/三个月/8 小时），值 <10 也查、
// 精确匹配（差 1 即错）。泛指与日期治理：
// - 中文值为一（一天/一次）不查；前缀 这/那/每/前/后/近/头/某/上/下/半 不查（这两天/每周）
// - 量词后紧跟 前/后/内 不查（两天前/三天内）；「周」后跟 一~日/末 不查（周日/周末）
// - 「月」「日」等日期数字已由日期规则处理；计数提取跑在原文上（strip 会误伤「三个月」）
const COUNT_UNITS = "天|次|条|笔|支|顿|周|个小时|个月|晚|小时|分钟|回";
const COUNT_ARABIC = new RegExp("(\\d+(?:\\.\\d+)?)\\s*(" + COUNT_UNITS + ")(?![a-zA-Z])", "g");
const COUNT_CJK = new RegExp("([一二两三四五六七八九十百]+)\\s*(" + COUNT_UNITS + ")", "g");
const COUNT_PREFIX_SKIP = /(这|那|每|前|后|近|头|某|上|下|半|末|次|初)$/;
const COUNT_AFTER_SKIP = /^[前后内一二三四五六日末]/;

export function extractCountedStats(text) {
  const out = [];
  const t = String(text);
  for (const re of [COUNT_ARABIC, COUNT_CJK]) {
    for (const m of t.matchAll(re)) {
      const value = re === COUNT_ARABIC ? Number(m[1]) : cnToNumber(m[1]).value;
      if (!Number.isFinite(value) || value <= 0) continue;
      const before = t.slice(Math.max(0, m.index - 1), m.index);
      const after = t.slice(m.index + m[0].length, m.index + m[0].length + 1);
      if (COUNT_AFTER_SKIP.test(after)) continue; // 两天前 / 周日
      if (re === COUNT_CJK && value === 1) continue; // 一天/一次 泛指
      if (COUNT_PREFIX_SKIP.test(before)) continue; // 这两天/每周/近三月
      out.push({ raw: m[0].replace(/\s+/g, ""), value, scaled: false, counted: true });
    }
  }
  // 同位去重（阿拉伯与中文不会重叠，防御重复匹配）
  const seen = new Set();
  return out.filter((x) => (seen.has(x.raw) ? false : (seen.add(x.raw), true)));
}

export function splitSentences(text) {
  const parts = [];
  for (const line of String(text).split("\n")) {
    const segs = line.match(/[^。！？!?；;]+[。！？!?；;]?|[^。！？!?；;]+$/g) ?? [line];
    for (const s of segs) {
      const sub = s.split(/(?<=[.](?:\s))(?=[A-Z*\-•])/);
      parts.push(...sub);
    }
  }
  return parts.map((s) => s.trim()).filter(Boolean);
}

/**
 * 逐句核对：返回数字白名单里找不到的句子。
 * 传入 bindings（账本里每一天各笔的金额与角色）时，同时核对「一个日期 + 金额 + 业务角色」的错绑；
 * 传入 metricBindings（非财务逐日指标，如睡眠小时/步数/习惯数值/任务数）时，同时核对「一个日期 + 指标」的错绑；
 * 传入 financeRoleSummary 时，核对未点名具体日期的「原价 vs 退款 vs 实付」角色错绑。
 */
export function flagSentenceNumbers(text, allowed, bindings = [], metricBindings = [], financeRoleSummary = null) {
  const flagged = [];
  for (const sentence of splitSentences(text)) {
    const stats = [...extractStats(sentence, { decimals: true }), ...extractCountedStats(sentence)];
    const bad = stats.filter((x) => !statMatches(x, allowed));
    const bind = flagDateAmountMisbindings(sentence, bindings)[0];
    const roleBind = flagFinanceRoleMisbindings(sentence, bindings, financeRoleSummary)[0];
    const metricBind = flagDateMetricMisbindings(sentence, metricBindings)[0];
    const numbers = bad.map((b) => b.raw);
    if (bind) numbers.push(...bind.numbers);
    if (roleBind) numbers.push(...roleBind.numbers);
    if (metricBind) numbers.push(...metricBind.numbers);
    if (numbers.length) flagged.push({ sentence, numbers });
  }
  return flagged;
}

// ── 日期—金额错绑核对（2026-12-27 HoloAI 财务可信度专项）────────────────────
// 数字白名单是逐个数字看的：「真实金额配错误日期」「A 行的日期配 B 行的金额」，
// 每个数字单独都在清单里，白名单拦不住（用户实报：AI 把 106 元的猫砂写到了另一个日期上）。
// 规则：一句话只点名一个具体日期（12月5日 / 12-05）且写了带单位的金额（¥、元、块）时，
// 每个金额都必须是账本里「这一天」某一笔的原价 / 实付 / 退款之一（精确到分）；对不上即标记。
// 多个日期、或没有带单位的金额时不核——跨行合计、比例、日均等合法说法不受影响。

const MONEY_RE = /[¥￥]\s*([0-9][0-9,]*(?:\.[0-9]+)?)\s*(万|千|k|K)?|([0-9][0-9,]*(?:\.[0-9]+)?)\s*(万|千)?\s*(?:元|块钱|块)(?![a-zA-Z])/g;
const DAY_RE = /(?<![0-9.])([0-9]{1,2})\s*月\s*([0-9]{1,2})\s*[日号](?![0-9])|(?<![0-9])([0-9]{1,2})-([0-9]{1,2})(?![0-9])/g;

/** 带单位的金额：¥1,659 / 106.57 元 / 3 万 / 500 块（附带在文本中的偏移，便于判断紧邻业务角色） */
export function extractMoneyMentions(text) {
  const out = [];
  const src = String(text);
  for (const m of src.matchAll(MONEY_RE)) {
    const raw = m[1] ?? m[3];
    const unit = m[2] ?? m[4];
    let v = Number(String(raw).replace(/,/g, ""));
    if (unit === "万") v *= 10000;
    else if (unit === "千" || unit === "k" || unit === "K") v *= 1000;
    if (Number.isFinite(v)) out.push({ raw: m[0].trim(), value: v, index: m.index ?? 0, length: m[0].length });
  }
  return out;
}

/** 安全切分小句：保护千分位数字内部的英文逗号（如 1,659 / 5,579.57）与成对括号，绝不把金额或括号切碎 */
export function splitClausesSafe(sentence) {
  const src = String(sentence ?? "");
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
    const isBreak = parenDepth === 0 && (ch === "，" || ch === "；" || ch === ";" || (ch === "," && !isThousandsComma));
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

const ROLE_GROSS_COMPOUND_RE = /(?:原价|退款前|退前|原始金额|原始支出|原本|未退款前|before\s+refund|gross(?:\s+amount)?|original\s+price)(?:[^，,。；;]{0,6}?)(?:花了?|支出|消费|共计?|合计|为|是|约)?/gi;
const ROLE_NET_COMPOUND_RE = /(?:(?:退款后|扣完?退款后|扣除退款后|折后)(?:[^，,。；;]{0,6}?))?(?:实付|净付|净支出|实际支出|实际付了?|实际自付|只?自付了?|净花了?|实际花了?|最终支出|最终花了?|实际承担|净消费|net\s+paid|net\s+spend|actually\s+spent|actually\s+paid|final\s+spend)(?:\s*(?:为|是|共|合计|约))?/gi;
const ROLE_REFUND_ONLY_RE = /(?:退款(?!前|后)|退回|退了|已退|退还|退单|返还|退款拿回|refunded|refund)(?:\s*(?:为|是|共|合计|约))?/gi;
const ROLE_PLAIN_SPEND_RE = /(?:一共花了?|总共花了?|花了|花费|支出|消费|spent)(?:\s*(?:为|是|共|合计|约))?/gi;

/**
 * 根据金额紧邻前文（最多 24 字，不跨非千分位分句标点）推断该金额在句中宣称的财务角色。
 * 优先级：复合明确角色（如「退款前一共花了」→ gross、「退款后实际自付」→ net）> 退款词 > 普通消费动词（花了/支出 → net）。
 */
export function inferMoneyRole(text, mentionIndex) {
  const start = Math.max(0, mentionIndex - 24);
  let prefix = String(text).slice(start, mentionIndex);
  // 只在非千分位逗号/中文标点处截断前文
  let cut = -1;
  for (let i = prefix.length - 1; i >= 0; i--) {
    const ch = prefix[i];
    const isThousands = ch === "," && i > 0 && /\d/.test(prefix[i - 1]) && i + 1 < prefix.length && /\d/.test(prefix[i + 1]);
    if (ch === "，" || ch === "；" || ch === ";" || ch === "。" || ch === "\n" || (ch === "," && !isThousands)) {
      cut = i;
      break;
    }
  }
  if (cut >= 0) prefix = prefix.slice(cut + 1);
  if (!prefix.trim()) return null;

  const candidates = [];
  for (const [role, re, priority] of [
    ["gross", ROLE_GROSS_COMPOUND_RE, 3],
    ["net", ROLE_NET_COMPOUND_RE, 3],
    ["refund", ROLE_REFUND_ONLY_RE, 2],
    ["net", ROLE_PLAIN_SPEND_RE, 1],
  ]) {
    let last = null;
    for (const m of prefix.matchAll(re)) last = m;
    if (last) {
      const end = (last.index ?? 0) + last[0].length;
      // 角色提示词必须紧邻当前金额（中间最多隔少量空白或货币符号）
      const tail = prefix.slice(end).trim();
      if (tail.length <= 4 && !/\d/.test(tail)) {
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

const moneyEqual = (a, b) => Math.abs(Math.abs(Number(a)) - Math.abs(Number(b))) < 0.005;

/**
 * 财务金额业务角色核验：拦截「原价当实付」「实付当退款」「退款当原价」等真数字错含义表达。
 * 1) 有具体日期时，按该日记录的 net / gross / refunded 分别精确到分比对；
 * 2) 无具体日期但有 financeRoleSummary 时，检查金额是否属于所宣称角色（仅属于互斥角色即拦截）。
 */
export function flagFinanceRoleMisbindings(text, bindings = [], roleSummary = null) {
  const hasStructuredBindings = Array.isArray(bindings) && bindings.some((b) => typeof b?.net === "number");
  const hasSummary = Boolean(roleSummary && roleSummary.hasRefund);
  if (!hasStructuredBindings && !hasSummary) return [];

  const flagged = [];
  for (const sentence of splitSentences(text)) {
    const clauses = splitClausesSafe(sentence);
    const bad = [];
    let carriedDay = null;
    for (const clause of clauses) {
      const days = extractDayMentions(clause);
      const money = extractMoneyMentions(clause);
      const activeDay = days.length === 1 ? days[0] : (days.length === 0 ? carriedDay : null);
      if (days.length === 1 && money.length === 0) carriedDay = days[0];
      else if (days.length > 0 || money.length > 0) carriedDay = null;

      for (const m of money) {
        const role = inferMoneyRole(clause, m.index);
        if (!role) continue;
        if (activeDay && hasStructuredBindings) {
          const dayRows = bindings.filter((b) => b.month === activeDay.month && b.day === activeDay.day && typeof b.net === "number");
          if (dayRows.length > 0) {
            const roleMatched = dayRows.some((r) => {
              if (role === "net") return moneyEqual(r.net, m.value);
              if (role === "gross") return moneyEqual(r.gross, m.value);
              if (role === "refund") return r.refunded > 0 && moneyEqual(r.refunded, m.value);
              return true;
            });
            if (!roleMatched) {
              const roleLabel = role === "net" ? "实付" : role === "gross" ? "原价" : "退款";
              bad.push(`${m.raw}（与${activeDay.month}月${activeDay.day}日${roleLabel}不符）`);
            }
            continue;
          }
        }
        if (hasSummary) {
          const inNet = (roleSummary.netValues ?? []).some((v) => moneyEqual(v, m.value));
          const inGross = (roleSummary.grossValues ?? []).some((v) => moneyEqual(v, m.value));
          const inRefund = (roleSummary.refundValues ?? []).some((v) => moneyEqual(v, m.value));
          if (role === "net" && !inNet && (inGross || inRefund)) {
            bad.push(`${m.raw}（不是实付金额）`);
          } else if (role === "refund" && !inRefund && (inNet || inGross)) {
            bad.push(`${m.raw}（不是退款金额）`);
          } else if (role === "gross" && !inGross && (inNet || inRefund)) {
            bad.push(`${m.raw}（不是原价金额）`);
          }
        }
      }
    }
    if (bad.length) flagged.push({ sentence, numbers: bad, roleBinding: true });
  }
  return flagged;
}

/** 具体到日的日期：12月5日 / 12-05（「12月」这种只到月的不算） */
export function extractDayMentions(text) {
  const out = [];
  for (const m of String(text).matchAll(DAY_RE)) {
    const month = Number(m[1] ?? m[3]);
    const day = Number(m[2] ?? m[4]);
    if (month >= 1 && month <= 12 && day >= 1 && day <= 31) out.push({ raw: m[0].trim(), month, day });
  }
  return out;
}

/**
 * 逐句找「一个日期 + 带单位金额」且金额不属于那一天任何一笔的句子。
 * bindings: [{ month, day, values: [原价, 实付, 退款…] }]
 */
export function flagDateAmountMisbindings(text, bindings) {
  if (!Array.isArray(bindings) || bindings.length === 0) return [];
  const flagged = [];
  for (const sentence of splitSentences(text)) {
    const days = extractDayMentions(sentence);
    if (days.length !== 1) continue;
    const money = extractMoneyMentions(sentence);
    if (money.length === 0) continue;
    const { month, day } = days[0];
    const values = bindings.filter((b) => b.month === month && b.day === day).flatMap((b) => b.values);
    const bad = money.filter((m) => !values.some((v) => Math.abs(Math.abs(Number(v)) - Math.abs(m.value)) < 0.005));
    if (bad.length) flagged.push({ sentence, numbers: bad.map((b) => `${b.raw}（日期与金额对不上）`), binding: true });
  }
  return flagged;
}

// ── 全域非财务「日期—指标」错绑核对（2026-12-27 HoloAI 全局可信度统一改造）──────────
// 规则与日期—金额同源：一句话点名具体日期且带有非财务指标单位（小时/步/ml/升/kg/分钟）时，
// 按分句逐段绑定「最近日期 + 指标值」，校验该指标值是否确实存在于那一天的真实记录中。
const METRIC_UNIT_RE = /([0-9][0-9,]*(?:\.[0-9]+)?)\s*(小时|个小时|h\b|步|ml|mL|ML|毫升|升|L(?![a-zA-Z])|kg|KG|公斤|斤|分钟|min\b)/g;

function normalizeMetricKindAndValue(rawNum, rawUnit) {
  const num = Number(String(rawNum).replace(/,/g, ""));
  if (!Number.isFinite(num)) return null;
  const u = rawUnit.toLowerCase();
  if (u === "小时" || u === "个小时" || u === "h") return { kind: "sleep", value: num, tolerance: 0.15 };
  if (u === "步") return { kind: "steps", value: num, tolerance: Math.max(5, num * 0.02) };
  if (u === "ml" || u === "毫升") return { kind: "habit", value: num, tolerance: Math.max(0.5, num * 0.02) };
  if (u === "升" || u === "l") return { kind: "habit", value: num * 1000, altValue: num, tolerance: Math.max(0.5, num * 0.02) };
  if (u === "kg" || u === "公斤") return { kind: "weight", value: num, tolerance: 0.15 };
  if (u === "斤") return { kind: "weight", value: num / 2, altValue: num, tolerance: 0.15 };
  if (u === "分钟" || u === "min") return { kind: "duration", value: num, tolerance: 1 };
  return null;
}

/**
 * 逐分句校验「一个日期 + 带单位非财务指标」是否与该日真实记录一致。
 * metricBindings: [{ month, day, kind: "sleep"|"steps"|"habit"|"weight"|"duration", values: [number] }]
 */
export function flagDateMetricMisbindings(text, metricBindings) {
  if (!Array.isArray(metricBindings) || metricBindings.length === 0) return [];
  const flagged = [];
  for (const sentence of splitSentences(text)) {
    // 按安全小句拆分（保护千分位逗号如 8,500 步），支持「12月5日睡了 5.1 小时，12月6日睡了 8.2 小时」这种并列句
    const clauses = splitClausesSafe(sentence);
    const badAll = [];
    for (const clause of clauses) {
      const days = extractDayMentions(clause);
      if (days.length !== 1) continue;
      const { month, day } = days[0];
      const matches = [...clause.matchAll(METRIC_UNIT_RE)];
      if (matches.length === 0) continue;
      for (const m of matches) {
        const parsed = normalizeMetricKindAndValue(m[1], m[2]);
        if (!parsed) continue;
        // 仅当 bindings 中存在该 kind 的绑定记录时才校验，避免无此域绑定时误杀
        const hasKindInBindings = metricBindings.some((b) => b.kind === parsed.kind);
        if (!hasKindInBindings) continue;
        const dayValues = metricBindings
          .filter((b) => b.month === month && b.day === day && b.kind === parsed.kind)
          .flatMap((b) => b.values);
        const matched = dayValues.some((v) => {
          const n = Number(v);
          if (!Number.isFinite(n)) return false;
          if (Math.abs(n - parsed.value) <= parsed.tolerance) return true;
          if (parsed.altValue !== undefined && Math.abs(n - parsed.altValue) <= parsed.tolerance) return true;
          return false;
        });
        if (!matched) {
          badAll.push(`${m[0].trim()}（${month}月${day}日指标对不上）`);
        }
      }
    }
    if (badAll.length) flagged.push({ sentence, numbers: badAll, binding: true });
  }
  return flagged;
}
