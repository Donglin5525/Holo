// 深度报告 C 方案（2026-11-07 设计）：事实清单计算器——纯程序从加密快照算出带编号的
// 事实（F001…），模型写作只许引用这些数字。口径与实验 facts2/facts3（Python）一致：
// 上期=紧邻前移同长度窗口；自然月口径算个人历史；带 project 的支出单列为一次性项目；
// 收入按分类拆开并标注疑似退款；备注跨条同词归并到人/事；习惯给中断与恢复的规律；
// 一起变化检查与 iOS 生活体检台账同口径（对齐≥10 天、|r|≥0.35、Top3）。
// 快照自带的 financeEvidenceLedger / crossDomainCheckup 台账文本原文收录（不重算），
// 且 crossDomainCheckup 在场时跳过本文件的习惯本期对比行（台账带每周目标口径更准）。
import { AsyncLocalStorage } from "node:async_hooks";
import { extractStats, extractCountedStats } from "./numberCheck.js";
import { computeGenericComponents } from "./componentComputator.js";
import { computeGoalComponents } from "./goalComponents.js";
import { ALL_ANALYSIS_DOMAINS } from "./domainRouter.js";

const VALID_DOMAIN_SET = new Set(ALL_ANALYSIS_DOMAINS);

/** 解析本次事实计算的领域范围：无 requestedDomains 或包含全部 6 域时按全域处理（兼容旧客户端） */
export function resolveSelectedDomains(snapshot) {
  const raw = snapshot?.answerTask?.requestedDomains;
  if (!Array.isArray(raw) || raw.length === 0) {
    return {
      domains: new Set(ALL_ANALYSIS_DOMAINS),
      isAll: true,
      includeCrossDomain: true,
    };
  }
  const picked = raw
    .filter((d) => typeof d === "string")
    .map((d) => d.trim().toLowerCase())
    .filter((d) => VALID_DOMAIN_SET.has(d));
  if (picked.length === 0 || picked.length >= ALL_ANALYSIS_DOMAINS.length) {
    return {
      domains: new Set(ALL_ANALYSIS_DOMAINS),
      isAll: true,
      includeCrossDomain: true,
    };
  }
  const domains = new Set(picked);
  const explicitCross = snapshot?.answerTask?.includeCrossDomain;
  const includeCrossDomain = domains.size >= 2 && explicitCross !== false;
  return { domains, isAll: false, includeCrossDomain };
}

const DEFAULT_TZ_OFFSET_MS = 8 * 3600 * 1000;
const tzStorage = new AsyncLocalStorage();
const getActiveTzOffsetMs = () => tzStorage.getStore() ?? DEFAULT_TZ_OFFSET_MS;

/** 解析客户端时区偏移（分钟）；未传时兼容默认 UTC+8 */
export function resolveTzOffsetMs(snapshot) {
  const raw = snapshot?.timeZoneOffsetMinutes
    ?? snapshot?.timezoneOffsetMinutes
    ?? snapshot?.clientTimezoneOffsetMinutes
    ?? snapshot?.answerTask?.timeZoneOffsetMinutes;
  const mins = Number(raw);
  if (Number.isFinite(mins) && mins >= -12 * 60 && mins <= 14 * 60) {
    return mins * 60 * 1000;
  }
  return DEFAULT_TZ_OFFSET_MS;
}

const WD = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"];

const fmt2 = (n) => (Math.round(n * 100) / 100).toFixed(2);
const g = (n) => Number(n.toFixed(1)).toString();
const mean = (xs) => xs.reduce((a, b) => a + b, 0) / xs.length;
const median = (xs) => {
  const s = [...xs].sort((a, b) => a - b);
  const mid = Math.floor(s.length / 2);
  return s.length % 2 ? s[mid] : (s[mid - 1] + s[mid]) / 2;
};
const localDate = (ms) => new Date(ms + getActiveTzOffsetMs());
const ymd = (ms) => localDate(ms).toISOString().slice(0, 10);
const md = (ms) => localDate(ms).toISOString().slice(5, 10);
const weekday = (ms) => WD[localDate(ms).getUTCDay()];
const monthKey = (ms) => localDate(ms).toISOString().slice(0, 7);

/** 主窗口=answerTask 冻结窗；无窗用快照全窗。上期=紧邻前移同长度（上界=本期起点） */
export function resolveAnalysisWindow(snapshot) {
  const genMs = Date.parse(snapshot?.generatedAt ?? "") || Date.now();
  const range = snapshot?.answerTask?.primaryTimeRange;
  const toMs = (v) => {
    const n = Number(v);
    if (!Number.isFinite(n)) return null;
    return n >= 1e11 ? n : n >= 1e8 ? n * 1000 : null;
  };
  if (range && toMs(range.start) != null && toMs(range.end) != null && toMs(range.start) < toMs(range.end)) {
    const start = toMs(range.start);
    const end = toMs(range.end);
    return {
      genMs,
      label: typeof range.label === "string" && range.label ? range.label : "分析范围",
      startMs: start,
      endMs: end,
      prevStartMs: start - (end - start),
      hasPrev: true,
    };
  }
  const days = Number(snapshot?.historyDays) > 0 ? Number(snapshot.historyDays) : 180;
  return {
    genMs,
    label: `快照全窗（最近${days}天）`,
    startMs: genMs - days * 86400_000,
    endMs: genMs,
    prevStartMs: null,
    hasPrev: false,
  };
}

/** 自然月跨度按「快照全窗」（historyDays），与问句冻结窗无关——个人历史不被问句窗口截断 */
function monthSpans(snapshot) {
  const genMs = Date.parse(snapshot?.generatedAt ?? "") || Date.now();
  const days = Number(snapshot?.historyDays) > 0 ? Number(snapshot.historyDays) : 180;
  const startMs = genMs - days * 86400_000;
  const endMs = genMs;
  const spans = [];
  const tzMs = getActiveTzOffsetMs();
  let cur = Date.UTC(new Date(startMs + tzMs).getUTCFullYear(), new Date(startMs + tzMs).getUTCMonth(), 1) - tzMs;
  for (;;) {
    const d = localDate(cur);
    const next = Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + 1, 1) - tzMs;
    if (cur >= endMs) break;
    const label = `${d.getUTCMonth() + 1}月`;
    const full = cur >= startMs && next <= endMs;
    const partialLabel = cur < startMs ? `${d.getUTCMonth() + 1}月（${localDate(startMs).getUTCDate()}日起）` : next > endMs ? `${d.getUTCMonth() + 1}月（1-${localDate(endMs).getUTCDate()}日）` : label;
    spans.push({ label: partialLabel, full, start: Math.max(cur, startMs), end: Math.min(next, endMs) });
    cur = next;
  }
  return spans;
}

class Sheet {
  constructor() {
    this.lines = [];
    this.entries = [];
    this.headers = [];
    this.n = 0;
    this.currentSection = null;
  }
  header(text) {
    this.headers.push(text);
    this.lines.push(text);
  }
  section(title) {
    this.currentSection = title;
    this.lines.push("", `【${title}】`);
  }
  note(text) {
    this.lines.push(`     ${text}`);
  }
  add(text) {
    this.n += 1;
    const id = `F${String(this.n).padStart(3, "0")}`;
    this.entries.push({ id, text, section: this.currentSection });
    this.lines.push(`${id} ${text}`);
    return id;
  }
  build() {
    const whitelist = [];
    const seen = new Set();
    for (const h of this.headers) {
      // 头部含窗口天数等「背景数字」，报告可能引用，一并进白名单
      for (const v of [...extractStats(h), ...extractCountedStats(h)].map((x) => x.value)) {
        const k = v.toFixed(2);
        if (!seen.has(k)) { seen.add(k); whitelist.push(v); }
      }
    }
    for (const e of this.entries) {
      // 计数白名单保留 counted 标记（与报告侧精确匹配）；普通数值沿用 ±2%
      const stats = [...extractStats(e.text), ...extractCountedStats(e.text)];
      e.values = stats.map((s) => s.value);
      for (const stat of stats) {
        const k = stat.counted ? `c:${stat.raw}` : stat.value.toFixed(2);
        if (!seen.has(k)) {
          seen.add(k);
          whitelist.push(stat);
        }
      }
    }
    return { text: `${this.lines.join("\n").trim()}\n`, entries: this.entries, whitelist }; // whitelist 元素为 {value, counted?}
  }
}

function financeRows(snapshot) {
  const dataset = snapshot?.datasets?.["finance.transactions"];
  const rawRows = dataset?.rows ?? [];
  const valid = [];
  let droppedInvalid = 0;
  for (const r of rawRows) {
    if (!r || typeof r.occurredAt !== "string") {
      droppedInvalid += 1;
      continue;
    }
    const t = Date.parse(r.occurredAt);
    const amt = Number(r.amount);
    const ref = r.refunded == null ? 0 : Number(r.refunded);
    const gross = r.grossAmount == null ? amt + ref : Number(r.grossAmount);
    if (!Number.isFinite(t) || !Number.isFinite(amt) || !Number.isFinite(ref) || !Number.isFinite(gross)) {
      droppedInvalid += 1;
      continue;
    }
    const currency = String(r.currency || "CNY").trim().toUpperCase() || "CNY";
    valid.push({ ...r, t, amount: amt, refunded: ref, grossAmount: gross, currency });
  }
  valid.datasetMissing = dataset == null;
  valid.droppedInvalid = droppedInvalid;
  return valid;
}

const isFullRefundRow = (r) => (Number(r.refunded) || 0) > 0.004 && Math.abs(Number(r.amount) || 0) <= 0.004;
const isEffectiveExpense = (r) => expense(r) && !isFullRefundRow(r);
const isPrimaryCurrency = (r) => (r.currency || "CNY") === "CNY";

const inWin = (t, s, e) => t >= s && t <= e;
// 固定支出（周期自动扣款，iOS 端标 fixed=true）不是一次性项目——绑了 SpendingProject
// 也不能进「一次性项目拆分」剔除日常支出（2026-11-21，与 fixed 标记同批交付）
const isFixed = (r) => r.fixed === true;
const isProj = (r) => Boolean(r.project) && !isFixed(r);
const expense = (r) => r.type === "expense";
/** 带退款的支出行：amount 已是实际支出（iOS 把退款折回原支出），grossAmount/refunded 用来还原「支出 X、退款 Y、实际 Z」 */
const amountNarration = (r) => {
  const refunded = Number(r.refunded) || 0;
  if (refunded <= 0) return `${fmt2(r.amount)} 元`;
  const gross = Number(r.grossAmount) || Number(r.amount) + refunded;
  return `支出 ${fmt2(gross)} 元，退款 ${fmt2(refunded)} 元，实际支出 ${fmt2(r.amount)} 元`;
};
const total = (rs) => rs.reduce((a, r) => a + (Number(r.amount) || 0), 0);
const byCat = (rs) => {
  const out = new Map();
  for (const r of rs) {
    const k = r.category || "未分类";
    const cur = out.get(k) ?? { sum: 0, n: 0 };
    cur.sum += Number(r.amount) || 0;
    cur.n += 1;
    out.set(k, cur);
  }
  return out;
};
/** 与 Python 实验一致的「多了/少了」句式 */
function delta(cur, prev, unit = "元", digits = 2) {
  const d = cur - prev;
  if (Math.abs(d) < 0.005) return "持平";
  const pct = prev ? `（${d >= 0 ? "+" : "-"}${Math.abs((d / prev) * 100).toFixed(1)}%）` : "（上期为 0，无法算幅度）";
  return `${d >= 0 ? "多了" : "少了"} ${Math.abs(d).toFixed(digits)} ${unit}${pct}`;
}

function financeSection(S, snapshot, rows, w) {
  if (rows.datasetMissing) {
    S.section("财务·总览（数据缺失）");
    S.add("财务数据暂不可用（快照未包含 finance.transactions 数据集，可能采集失败或未上传），无法核对本期支出总额与笔数，禁止按 0 元处理。");
    return { cur: [], prev: [], dailyCur: [], dailyPrev: [], hasProj: false };
  }
  const allCur = rows.filter((r) => expense(r) && inWin(r.t, w.startMs, w.endMs));
  const allPrev = w.hasPrev ? rows.filter((r) => expense(r) && inWin(r.t, w.prevStartMs, w.startMs - 1)) : [];
  // 按币种严格隔离：CNY 主汇总绝不混入 USD/EUR 等外币；有效消费笔数排除全额退款（net == 0 && refunded > 0）
  const cur = allCur.filter((r) => isPrimaryCurrency(r) && isEffectiveExpense(r));
  const prev = allPrev.filter((r) => isPrimaryCurrency(r) && isEffectiveExpense(r));
  const curFullRefundCount = allCur.filter((r) => isPrimaryCurrency(r) && isFullRefundRow(r)).length;
  const foreignCur = allCur.filter((r) => !isPrimaryCurrency(r) && isEffectiveExpense(r));

  S.section("财务·总览（全部支出，含一次性项目）");
  if (rows.droppedInvalid > 0) {
    S.add(`数据清洗提示：发现并剔除 ${rows.droppedInvalid} 条金额或日期异常的畸形财务记录（不计入合计）。`);
  }
  const fullRefundNote = curFullRefundCount > 0 ? `（另有 ${curFullRefundCount} 笔全额退款已归零，不计入有效消费笔数）` : "";
  S.add(`本期支出合计 ${fmt2(total(cur))} 元，共 ${cur.length} 笔${fullRefundNote}。`);
  if (foreignCur.length > 0) {
    const byCurrency = new Map();
    for (const r of foreignCur) {
      const b = byCurrency.get(r.currency) ?? { sum: 0, n: 0 };
      b.sum += Number(r.amount) || 0;
      b.n += 1;
      byCurrency.set(r.currency, b);
    }
    for (const [currency, stat] of byCurrency.entries()) {
      S.add(`外币支出（${currency}，无汇率依据，严禁按 1:1 折算并入人民币）：本期合计 ${fmt2(stat.sum)} ${currency}，共 ${stat.n} 笔。`);
    }
  }
  if (w.noPrevRecords) {
    S.add(`上期没有记账记录（第一条账单在 ${ymd(w.firstFinMs)}），本期不做和上期的增减对比；没记账不等于没花钱。`);
  }
  if (w.hasPrev) {
    S.add(`上期支出合计 ${fmt2(total(prev))} 元，共 ${prev.length} 笔；总支出比上期${delta(total(cur), total(prev))}。`);
  }
  const hasProj = [...cur, ...prev].some(isProj);
  let dailyCur = cur;
  let dailyPrev = prev;
  if (hasProj) {
    S.section("财务·一次性项目拆分（带「项目」标记的支出，比如一趟旅行）");
    const projects = new Set([...cur, ...prev].filter(isProj).map((r) => r.project));
    for (const p of projects) {
      S.add(`项目「${p}」：本期 ${fmt2(total(cur.filter((r) => r.project === p)))} 元（${cur.filter((r) => r.project === p).length} 笔）；上期 ${fmt2(total(prev.filter((r) => r.project === p)))} 元（${prev.filter((r) => r.project === p).length} 笔）。`);
    }
    dailyCur = cur.filter((r) => !isProj(r));
    dailyPrev = prev.filter((r) => !isProj(r));
    S.add(`剔除项目后的日常支出：本期 ${fmt2(total(dailyCur))} 元（${dailyCur.length} 笔），上期 ${fmt2(total(dailyPrev))} 元（${dailyPrev.length} 笔）；日常支出比上期${delta(total(dailyCur), total(dailyPrev))}。`);
    const dAll = total(cur) - total(prev);
    const dProj = total(cur.filter(isProj)) - total(prev.filter(isProj));
    const dDaily = total(dailyCur) - total(dailyPrev);
    if (Math.abs(dAll) > 0.005 && dProj * dAll > 0 && Math.abs(dProj) <= Math.abs(dAll)) {
      S.add(`拆开看：总支出的变化里，${((Math.abs(dProj) / Math.abs(dAll)) * 100).toFixed(1)}% 来自一次性项目，其余来自日常支出。`);
    } else if (Math.abs(dProj) > 0.005 && Math.abs(dDaily) > 0.005 && dProj * dDaily < 0) {
      S.add(`拆开看：项目支出${delta(total(cur.filter(isProj)), total(prev.filter(isProj)))}，日常支出${delta(total(dailyCur), total(dailyPrev))}，两者方向相反，不能合并归因。`);
    }
  }
  // 固定支出单独成节（2026-11-21 东林拍板：AI 要能识别哪些消费来自固定支出）
  const fixedCur = cur.filter(isFixed);
  if (fixedCur.length) {
    const fixedPrev = prev.filter(isFixed);
    S.section("财务·固定支出（周期自动扣款，如房租、订阅）");
    S.add(`本期固定支出自动记账 ${fixedCur.length} 笔，合计 ${fmt2(total(fixedCur))} 元${w.hasPrev ? `；上期 ${fixedPrev.length} 笔，合计 ${fmt2(total(fixedPrev))} 元` : ""}。这些记录的时刻是系统生成时写入的（常见为 00:00），不代表实际扣款时间，也不是手动补记。`);
    const topFixed = [...fixedCur].sort((a, b) => b.amount - a.amount).slice(0, 5);
    for (const r of topFixed) {
      S.add(`固定支出：${r.project ? `项目「${r.project}」` : `分类 ${r.category}`}，每期 ${fmt2(r.amount)} 元。`);
    }
  }
  incomeSection(S, rows, w);
  categorySection(S, dailyCur, dailyPrev, w, hasProj);
  bandsSection(S, dailyCur, dailyPrev, w, hasProj);
  S.section("财务·本期单笔最大的 10 笔");
  for (const r of [...cur].sort((a, b) => b.amount - a.amount).slice(0, 10)) {
    S.add(`${ymd(r.t)} ${amountNarration(r)}，分类 ${r.category}，备注「${r.text || "无"}」${r.project ? `，项目 ${r.project}` : ""}。`);
  }
  const notes = new Map();
  for (const r of cur) {
    const key = (r.text || "").trim() || `（无备注·${r.category}）`;
    const c = notes.get(key) ?? { n: 0, sum: 0 };
    c.n += 1;
    c.sum += Number(r.amount) || 0;
    notes.set(key, c);
  }
  const rep = [...notes.entries()].filter(([, v]) => v.n >= 2).sort((a, b) => b[1].n - a[1].n || b[1].sum - a[1].sum).slice(0, 10);
  if (rep.length) {
    S.section("财务·本期出现次数最多的消费（备注完全相同的归并）");
    const prevNotes = new Map();
    for (const r of prev) {
      const key = (r.text || "").trim() || `（无备注·${r.category}）`;
      prevNotes.set(key, (prevNotes.get(key) ?? 0) + 1);
    }
    for (const [k, v] of rep) S.add(`「${k}」：${v.n} 次，合计 ${fmt2(v.sum)} 元，平均每次 ${fmt2(v.sum / v.n)} 元${w.hasPrev ? `；上期 ${prevNotes.get(k) ?? 0} 次` : ""}。`);
  }
  lateNightSection(S, cur, prev, w);
  tokenSection(S, cur, "本期", total(cur));
  return { cur, prev, dailyCur, dailyPrev, hasProj };
}

/** 22 点到次日 4 点的消费（排除 00:00 整的补记默认时刻） */
function lateNightSection(S, cur, prev, w) {
  const late = (rs) => rs.filter((r) => {
    const hm = r.occurredAt.slice(11, 16);
    if (hm === "00:00") return false;
    const h = localDate(r.t).getUTCHours();
    return h >= 22 || h < 4;
  });
  const lc = late(cur);
  const lp = late(prev);
  if (lc.length + lp.length < 3) return;
  S.add(`22 点到次日 4 点之间的消费（不含 00:00 整的补记）：本期 ${lc.length} 笔，合计 ${fmt2(total(lc))} 元${w.hasPrev ? `；上期 ${lp.length} 笔，合计 ${fmt2(total(lp))} 元` : ""}。`);
}

/**
 * 购物小账明细事实计算（仅当快照含 finance.line_items 时触发，旧快照零影响）。
 * 核心口径：
 * - 分母与总支出对齐主账单 finance.transactions（严禁把明细实付相加到总支出）；
 * - paidAmount 已是该行实付总价，绝不再乘 quantity；
 * - 统计购买次数按去重 transactionId，购买天数按本地日期去重；
 * - 缺规格/零基价时不编造单位价与涨跌。
 */
function isAncillaryReceiptFee(row) {
  if (row?.isAncillaryFee === true) return true;
  const name = String(row?.name ?? row?.itemName ?? "").toLowerCase();
  if (!name) return false;
  const realGoodsWhitelist = ["垃圾袋", "保鲜袋", "密封袋", "收纳袋", "真空袋", "拾便袋", "储奶袋", "茶包", "洗衣袋", "文件袋", "压缩袋", "trash bag", "garbage bag", "ziploc", "storage bag", "freezer bag"];
  if (realGoodsWhitelist.some((w) => name.includes(w))) return false;
  const feeKeywords = ["购物袋", "塑料袋", "环保袋", "手提袋", "无纺布袋", "保温袋", "冷藏袋", "冰袋", "包装费", "打包费", "餐盒费", "餐盒", "餐具费", "一次性餐具", "筷子费", "配送费", "运费", "跑腿费", "快递费", "邮费", "外送费", "基础运费", "服务费", "shopping bag", "plastic bag", "carry bag", "bag fee", "delivery fee", "shipping fee", "packaging fee", "service fee"];
  return feeKeywords.some((k) => name.includes(k));
}

function fallbackVariantIdentity(item) {
  const brandNormMap = new Set(["member's mark", "mm", "山姆"]);
  const rawBrand = String(item.brand ?? "").trim().toLowerCase();
  const brandKey = rawBrand ? (brandNormMap.has(rawBrand) ? "mm" : rawBrand) : "";
  let base = String(item.name ?? "").trim().toLowerCase();
  const specStrip = [
    /\d+(?:\.\d+)?\s*(?:kg|千克|公斤|斤|ml|毫升|l|升|g|克|枚|个|颗|只|包|袋|瓶|罐|盒|片|支|抽|卷|听|桶)\s*[xX×*]\s*\d+(?:\.\d+)?/gi,
    /\d+(?:\.\d+)?\s*[xX×*]\s*\d+(?:\.\d+)?\s*(?:kg|千克|公斤|斤|ml|毫升|l|升|g|克|枚|个|颗|只|包|袋|瓶|罐|盒|片|支|抽|卷|听|桶)/gi,
    /\d+(?:\.\d+)?\s*(?:kg|千克|公斤|斤|ml|毫升|l|升|g|克|枚|个|颗|只|包|袋|瓶|罐|盒|片|支|抽|卷|听|桶)/gi,
    /[xX×*]\s*\d+/gi,
    /(?:袋装|盒装|瓶装|罐装|桶装|箱装|大包装|家庭装|量贩装|分享装|升级装|装)/gi,
    /[()（）[\]【】]/g,
  ];
  for (const re of specStrip) base = base.replace(re, " ");
  base = base.replace(/\s+/g, "").trim() || String(item.name ?? "").toLowerCase();

  const qualifierGroups = [
    ["m9", "m7", "m6", "m5", "m4", "m3"],
    ["和牛", "安格斯", "澳洲", "进口", "国产"],
    ["谷饲", "草饲"],
    ["原切", "调理", "合成", "整切"],
    ["雪花", "上脑", "眼肉", "西冷", "菲力", "板腱", "牛腩", "胸腹", "肥牛"],
    ["浅烘", "中烘", "深烘", "中浅烘", "中深烘"],
    ["意式", "美式", "拼配", "单品", "耶加雪菲", "瑰夏", "冷萃", "挂耳", "速溶", "冻干", "胶囊", "咖啡豆", "咖啡粉", "低因"],
    ["脱脂", "低脂", "全脂", "无糖", "零糖", "0糖", "低糖", "含糖", "有机", "a2", "厚乳", "燕麦", "巴氏", "常温"],
    ["1段", "2段", "3段", "4段", "一段", "二段", "三段", "四段"],
    ["原味", "辣味", "香辣", "麻辣", "芝士", "海苔"],
  ];
  const fullLower = `${rawBrand} ${String(item.name ?? "").toLowerCase()}`;
  const qualifiers = [];
  for (const group of qualifierGroups) {
    for (const w of group) {
      if (fullLower.includes(w) && !qualifiers.includes(w)) qualifiers.push(w);
    }
  }
  qualifiers.sort();
  const key = `b:${brandKey || "_"}::n:${base}::q:${qualifiers.join("|")}`;
  const displayBase = String(item.name ?? "").replace(specStrip[2], "").trim() || String(item.name ?? "未命名商品");
  const displayTitle = item.brand && !displayBase.toLowerCase().includes(item.brand.toLowerCase())
    ? `${item.brand} ${displayBase}`
    : displayBase;
  return { variantKey: key, displayTitle };
}

function mergeVariantOccurrencesByTx(rows) {
  const byTx = new Map();
  for (const r of rows) {
    const k = r.txId || `${r.day}::${r.t}`;
    const list = byTx.get(k) ?? [];
    list.push(r);
    byTx.set(k, list);
  }
  const merged = [];
  for (const group of byTx.values()) {
    const sorted = [...group].sort((a, b) => b.paidAmount - a.paidAmount);
    const anchor = sorted[0];
    const totalPaid = group.reduce((a, r) => a + r.paidAmount, 0);
    const totalQty = group.reduce((a, r) => a + r.quantity, 0);
    const includesFreeGift = group.some((r) => r.paidAmount <= 0 || r.isFreeGift);
    const hasUnallocatedRefund = group.some((r) => r.hasUnallocatedRefund);
    const currencies = new Set(group.map((r) => r.currency || "CNY"));
    const currency = currencies.size === 1 ? [...currencies][0] : "MIXED";

    let standardUnit = null;
    let standardAmount = null;
    let unitPricePerStandard = null;
    let unitPricePerJin = null;
    let unitComparable = false;

    if (group.length === 1) {
      standardUnit = anchor.standardUnit;
      standardAmount = anchor.standardAmount;
      unitPricePerStandard = anchor.unitPricePerStandard;
      unitPricePerJin = anchor.unitPricePerJin;
      unitComparable = Boolean(standardUnit && unitPricePerStandard > 0 && totalPaid > 0 && currency !== "MIXED");
    } else {
      const units = new Set(group.map((r) => r.standardUnit).filter(Boolean));
      const allHaveStdAmt = group.every((r) => Number.isFinite(r.standardAmount) && r.standardAmount > 0 && r.standardUnit);
      if (units.size === 1 && allHaveStdAmt && totalPaid > 0 && currency !== "MIXED") {
        standardUnit = [...units][0];
        standardAmount = group.reduce((a, r) => a + r.standardAmount, 0);
        if (standardUnit === "g") {
          unitPricePerStandard = Math.round((totalPaid / (standardAmount / 1000)) * 100) / 100;
          unitPricePerJin = Math.round((totalPaid / (standardAmount / 500)) * 100) / 100;
        } else if (standardUnit === "ml") {
          unitPricePerStandard = Math.round((totalPaid / (standardAmount / 1000)) * 100) / 100;
        } else if (standardUnit === "pcs") {
          unitPricePerStandard = Math.round((totalPaid / standardAmount) * 100) / 100;
        }
        unitComparable = Boolean(unitPricePerStandard > 0);
      }
    }

    merged.push({
      t: anchor.t,
      day: anchor.day,
      txId: anchor.txId,
      currency,
      paidAmount: Math.round(totalPaid * 100) / 100,
      quantity: Math.round(totalQty * 1000) / 1000,
      includesFreeGift,
      hasUnallocatedRefund,
      standardUnit,
      standardAmount,
      unitPricePerStandard,
      unitPricePerJin,
      unitComparable,
      mergedLineCount: group.length,
    });
  }
  return merged.sort((a, b) => a.t - b.t);
}

function receiptLineItemSection(S, snapshot, financeRows, w) {
  const dsMeta = snapshot?.datasets?.["finance.line_items"];
  const rawItems = dsMeta?.rows ?? [];
  if (!Array.isArray(rawItems) || rawItems.length === 0) return;

  const parseItem = (r) => {
    const t = Date.parse(String(r.occurredAt ?? r.date ?? ""));
    if (!Number.isFinite(t)) return null;
    const paid = Number(r.paidAmount);
    if (!Number.isFinite(paid) || paid < 0) return null;
    const qty = Number(r.quantity);
    const name = String(r.itemName ?? "").trim() || "未命名商品";
    const brand = String(r.brand ?? "").trim();
    const specText = String(r.specText ?? "").trim();
    const fallbackId = fallbackVariantIdentity({ name, brand });
    const variantKey = (typeof r.variantKey === "string" && r.variantKey.trim()) ? r.variantKey.trim() : fallbackId.variantKey;
    const displayTitle = (typeof r.displayTitle === "string" && r.displayTitle.trim()) ? r.displayTitle.trim() : fallbackId.displayTitle;
    const rawStdAmt = Number(r.standardAmount);
    const rawUnit = typeof r.standardUnit === "string" && r.standardUnit ? r.standardUnit : null;
    const hasSpecStdAmt = Number.isFinite(rawStdAmt) && rawStdAmt > 0 && rawUnit;
    const rawUnitPrice = Number(r.unitPricePerStandard);
    const rawJinPrice = Number(r.unitPricePerJin);
    const derivedUnitPrice = Number.isFinite(rawUnitPrice) && rawUnitPrice > 0
      ? rawUnitPrice
      : (hasSpecStdAmt && paid > 0
        ? Math.round((paid / (rawUnit === "pcs" ? rawStdAmt : rawStdAmt / 1000)) * 100) / 100
        : null);
    const derivedJinPrice = Number.isFinite(rawJinPrice) && rawJinPrice > 0
      ? rawJinPrice
      : (hasSpecStdAmt && rawUnit === "g" && paid > 0
        ? Math.round((paid / (rawStdAmt / 500)) * 100) / 100
        : null);
    return {
      t,
      txId: String(r.transactionId ?? r.id ?? ""),
      day: ymd(t),
      merchant: String(r.merchant ?? "").trim(),
      name,
      brand,
      variantKey,
      displayTitle,
      specText,
      quantity: Number.isFinite(qty) && qty > 0 ? qty : 1,
      paidAmount: paid,
      currency: (typeof r.currency === "string" && r.currency.trim()) ? r.currency.trim().toUpperCase() : "CNY",
      isAncillaryFee: isAncillaryReceiptFee(r),
      isFreeGift: r.isFreeGift === true || paid <= 0,
      standardAmount: hasSpecStdAmt ? rawStdAmt : null,
      standardUnit: rawUnit,
      unitPricePerStandard: derivedUnitPrice,
      unitPricePerJin: derivedJinPrice,
      hasUnallocatedRefund: r.hasUnallocatedRefund === true,
    };
  };

  const allItems = rawItems.map(parseItem).filter(Boolean);
  const allNonAncillary = allItems.filter((r) => !r.isAncillaryFee);
  const curItemsAll = allItems.filter((r) => inWin(r.t, w.startMs, w.endMs));
  if (!curItemsAll.length) return;
  const curAncillary = curItemsAll.filter((r) => r.isAncillaryFee);
  const curItems = curItemsAll.filter((r) => !r.isAncillaryFee);
  const prevItems = w.hasPrev ? allNonAncillary.filter((r) => inWin(r.t, w.prevStartMs, w.startMs - 1)) : [];

  const curFinExp = financeRows.filter((r) => expense(r) && inWin(r.t, w.startMs, w.endMs));
  const denomTotal = total(curFinExp);
  const coveredTxIds = new Set(curItemsAll.map((r) => r.txId).filter(Boolean));
  const totalTxCount = curFinExp.length;
  const itemizedSum = curItemsAll.reduce((a, r) => a + r.paidAmount, 0);
  const ancillaryPaid = curAncillary.reduce((a, r) => a + r.paidAmount, 0);
  const unallocatedRefundCount = new Set(curItemsAll.filter((r) => r.hasUnallocatedRefund).map((r) => r.txId)).size;
  const curCurrencies = new Set(curItemsAll.map((r) => r.currency || "CNY"));
  const hasMixedCurrencies = curCurrencies.size > 1;

  S.section("财务·购物小账商品明细（仅作拆解，严禁与主账单总支出相加双计）");
  const totalSnapshotRows = Number(dsMeta?.totalRows);
  if (Number.isFinite(totalSnapshotRows) && totalSnapshotRows > rawItems.length) {
    const covFrom = typeof dsMeta?.coveredFrom === "string" ? dsMeta.coveredFrom.slice(0, 10) : "未知";
    S.add(`明细截断提示：购物明细快照因体积上限截断（保留最新 ${rawItems.length} / 总计 ${totalSnapshotRows} 条，覆盖至 ${covFrom}），更早明细未参与本次单品统计。`);
  }
  const txCovText = totalTxCount > 0 ? `${((coveredTxIds.size / totalTxCount) * 100).toFixed(1)}%` : "0.0%";
  S.add(`明细覆盖：本期 ${totalTxCount} 笔支出中 ${coveredTxIds.size} 笔含商品明细（覆盖率 ${txCovText}），已识别明细合计 ${fmt2(itemizedSum)} 元，主账单净支出分母 ${fmt2(denomTotal)} 元；金额为行实付总价，不再乘数量。`);
  if (hasMixedCurrencies) {
    S.add(`多币种提示：本期购物明细包含多种币种（${[...curCurrencies].sort().join("、")}），不跨币种直接混算单品占比或差价。`);
  }
  if (curAncillary.length > 0) {
    S.add(`已自动将 ${curAncillary.length} 笔购物袋/包装/配送等履约杂费（共 ${fmt2(ancillaryPaid)} 元）排除出商品排行、购买频次与比价，主账单净支出总额不受影响。`);
  }
  if (unallocatedRefundCount > 0) {
    S.add(`有 ${unallocatedRefundCount} 笔含商品明细的账单存在未分配到单品的部分退款，退款已计入主账单净额，未强行均摊到单品。`);
  }

  const aggregate = (list) => {
    const map = new Map();
    for (const r of list) {
      const k = r.variantKey;
      const cur = map.get(k) ?? {
        key: k,
        title: r.displayTitle,
        paid: 0,
        qty: 0,
        txIds: new Set(),
        days: new Set(),
        hasUnallocatedRefund: false,
        currencies: new Set(),
      };
      cur.paid += r.paidAmount;
      cur.qty += r.quantity;
      if (r.txId) cur.txIds.add(r.txId);
      cur.days.add(r.day);
      cur.currencies.add(r.currency || "CNY");
      if (r.hasUnallocatedRefund) cur.hasUnallocatedRefund = true;
      map.set(k, cur);
    }
    return map;
  };

  const curMap = aggregate(curItems);
  const top = [...curMap.values()].sort((a, b) => b.paid - a.paid).slice(0, 10);
  for (const item of top) {
    const refundNote = item.hasUnallocatedRefund ? "，含未分配到单品的部分退款" : "";
    if (hasMixedCurrencies || item.currencies.size > 1) {
      S.add(`商品「${item.title}」：涉及多币种（${[...item.currencies].sort().join("、")}），共 ${item.txIds.size} 次 / ${item.days.size} 天 / ${g(item.qty)} 件${refundNote}，不做人民币混算占比。`);
    } else {
      const share = denomTotal > 0 ? ((item.paid / denomTotal) * 100).toFixed(1) : "0.0";
      S.add(`商品「${item.title}」：实付 ${fmt2(item.paid)} 元（${item.txIds.size} 次 / ${item.days.size} 天 / ${g(item.qty)} 件，占主账单净支出 ${share}%${refundNote}）。`);
    }
  }
  if (!hasMixedCurrencies && top.length >= 3) {
    const top3 = top.slice(0, 3).reduce((a, x) => a + x.paid, 0);
    const share3 = denomTotal > 0 ? ((top3 / denomTotal) * 100).toFixed(1) : "0.0";
    S.add(`花费最多的前三样商品合计 ${fmt2(top3)} 元，占本期主账单净支出 ${share3}%。`);
  }

  // 同款单位价变化：基于全快照历史按 (variantKey, txId) 先合并同票多行与 0 元买赠，
  // 严格取「实际最新一笔 vs 实际上一笔」，绝不跳过缺规格的最新一笔去拿更早两笔冒充「这次」。
  const allRowsByVariant = new Map();
  for (const r of allNonAncillary) {
    if (!curMap.has(r.variantKey)) continue;
    const list = allRowsByVariant.get(r.variantKey) ?? [];
    list.push(r);
    allRowsByVariant.set(r.variantKey, list);
  }

  for (const item of top) {
    const historyRows = allRowsByVariant.get(item.key) ?? [];
    if (historyRows.length < 2) continue;
    const mergedPurchases = mergeVariantOccurrencesByTx(historyRows);
    if (mergedPurchases.length < 2) continue;
    const prevP = mergedPurchases[mergedPurchases.length - 2];
    const latestP = mergedPurchases[mergedPurchases.length - 1];
    if (!inWin(latestP.t, w.startMs, w.endMs)) continue;

    if (prevP.currency !== latestP.currency || prevP.currency === "MIXED" || latestP.currency === "MIXED") {
      S.add(`「${item.title}」价格对比不可直接计算：两次购买币种不同（${prevP.currency} vs ${latestP.currency}），不做跨币种直接比价。`);
      continue;
    }

    const boxDiff = latestP.paidAmount - prevP.paidAmount;
    const refundTag = (prevP.hasUnallocatedRefund || latestP.hasUnallocatedRefund) ? "（含未分配到单品的部分退款，未强行均摊）" : "";
    const giftTag = (prevP.includesFreeGift || latestP.includesFreeGift) ? "（含 0 元赠品/买赠合并折算）" : "";

    if (!prevP.unitComparable || !latestP.unitComparable || prevP.standardUnit !== latestP.standardUnit) {
      S.add(`「${item.title}」本次（${latestP.day}）与上次（${prevP.day}）相比：${!latestP.unitComparable ? "本次" : !prevP.unitComparable ? "上次" : "两次单位不一致，"}缺少可换算规格或有效基价，不做单位价涨跌判断${refundTag}。`);
      continue;
    }

    const pct = ((latestP.unitPricePerStandard - prevP.unitPricePerStandard) / prevP.unitPricePerStandard) * 100;
    const boxText = Math.abs(boxDiff) < 0.005 ? "整盒实付持平" : `整盒${boxDiff > 0 ? "贵" : "便宜"} ${fmt2(Math.abs(boxDiff))} 元`;
    if (prevP.standardUnit === "g" && prevP.unitPricePerJin != null && latestP.unitPricePerJin != null) {
      const kgDiff = latestP.unitPricePerStandard - prevP.unitPricePerStandard;
      const jinDiff = latestP.unitPricePerJin - prevP.unitPricePerJin;
      S.add(`「${item.title}」个人实付单位价变化：${boxText}，每公斤从 ${fmt2(prevP.unitPricePerStandard)} 元变为 ${fmt2(latestP.unitPricePerStandard)} 元（${kgDiff >= 0 ? "涨" : "降"} ${fmt2(Math.abs(kgDiff))} 元/kg，每斤${jinDiff >= 0 ? "贵" : "便宜"} ${fmt2(Math.abs(jinDiff))} 元，${pct >= 0 ? "+" : ""}${pct.toFixed(2)}%）${giftTag}${refundTag}。`);
    } else {
      const unitLabel = prevP.standardUnit === "ml" ? "L" : "件";
      const diff = latestP.unitPricePerStandard - prevP.unitPricePerStandard;
      S.add(`「${item.title}」个人实付单位价变化：${boxText}，每${unitLabel}从 ${fmt2(prevP.unitPricePerStandard)} 元变为 ${fmt2(latestP.unitPricePerStandard)} 元（${diff >= 0 ? "涨" : "降"} ${fmt2(Math.abs(diff))} 元，${pct >= 0 ? "+" : ""}${pct.toFixed(2)}%）${giftTag}${refundTag}。`);
    }
  }

  // 跨期购买频次变化（「哪些买得比上期勤」）
  if (w.hasPrev && prevItems.length) {
    const prevMap = aggregate(prevItems);
    const freqChanges = [];
    for (const [k, c] of curMap.entries()) {
      const p = prevMap.get(k);
      const pf = p ? p.txIds.size : 0;
      const df = c.txIds.size - pf;
      if (df > 0) freqChanges.push({ title: c.title, cf: c.txIds.size, pf, df, dq: c.qty - (p ? p.qty : 0), dp: c.paid - (p ? p.paid : 0) });
    }
    freqChanges.sort((a, b) => b.df - a.df || Math.abs(b.dp) - Math.abs(a.dp));
    for (const ch of freqChanges.slice(0, 5)) {
      S.add(`购买变勤「${ch.title}」：本期 ${ch.cf} 次（上期 ${ch.pf} 次，+${ch.df} 次），件数变化 ${ch.dq >= 0 ? "+" : ""}${g(ch.dq)}，金额变化 ${ch.dp >= 0 ? "+" : ""}${fmt2(ch.dp)} 元。`);
    }
  }
}

function incomeSection(S, rows, w) {
  const cur = rows.filter((r) => r.type === "income" && inWin(r.t, w.startMs, w.endMs));
  const prev = w.hasPrev ? rows.filter((r) => r.type === "income" && inWin(r.t, w.prevStartMs, w.startMs - 1)) : [];
  if (!cur.length && !prev.length) return;
  S.section("财务·收入构成");
  S.add(`本期收入合计 ${fmt2(total(cur))} 元（${cur.length} 笔）${w.hasPrev ? `；上期 ${fmt2(total(prev))} 元（${prev.length} 笔）；收入比上期${delta(total(cur), total(prev))}` : ""}。`);
  const expenseCats = new Set(rows.filter(expense).map((r) => r.category));
  const cw = byCat(cur);
  const cp = byCat(prev);
  for (const c of [...new Set([...cw.keys(), ...cp.keys()])].sort((a, b) => (cw.get(b)?.sum ?? 0) + (cp.get(b)?.sum ?? 0) - ((cw.get(a)?.sum ?? 0) + (cp.get(a)?.sum ?? 0)))) {
    const a = cw.get(c) ?? { sum: 0, n: 0 };
    const b = cp.get(c) ?? { sum: 0, n: 0 };
    S.add(`收入·${c}：本期 ${fmt2(a.sum)} 元（${a.n} 笔）${w.hasPrev ? `；上期 ${fmt2(b.sum)} 元（${b.n} 笔）；${delta(a.sum, b.sum)}` : ""}${expenseCats.has(c) ? "（该分类同时也是支出分类，这类收入可能是退款或报销，不是工资类收入）" : ""}。`);
  }
  for (const [name, xs] of [["本期", cur], ["上期", prev]]) {
    if (xs.length) {
      S.note(`${name}收入明细：${xs.sort((a, b) => a.t - b.t).map((r) => `${md(r.t)} ${fmt2(r.amount)} 元 ${r.category}${r.text ? `「${r.text}」` : ""}`).join("；")}`);
    }
  }
}

function categorySection(S, cur, prev, w, dailyOnly) {
  const base = total(cur);
  S.section(`财务·${dailyOnly ? "日常支出分类（剔除项目" : "支出分类"}${w.hasPrev ? "；上期为同长度前一段" : "；范围内全部支出"}）`);
  const cw = byCat(cur);
  const cp = byCat(prev);
  let cats = [...cw.keys()].sort((a, b) => cw.get(b).sum - cw.get(a).sum).slice(0, 10);
  if (w.hasPrev) {
    const movers = [...new Set([...cw.keys(), ...cp.keys()])]
      .sort((a, b) => Math.abs((cw.get(b)?.sum ?? 0) - (cp.get(b)?.sum ?? 0)) - Math.abs((cw.get(a)?.sum ?? 0) - (cp.get(a)?.sum ?? 0)))
      .slice(0, 8);
    cats = [...new Set([...cats, ...movers])];
  }
  for (const c of cats) {
    const a = cw.get(c) ?? { sum: 0, n: 0 };
    const b = cp.get(c) ?? { sum: 0, n: 0 };
    let line = `${c}：本期 ${fmt2(a.sum)} 元（${a.n} 笔，占${dailyOnly ? "日常" : "本期"}支出 ${base ? ((a.sum / base) * 100).toFixed(1) : "0.0"}%）`;
    if (w.hasPrev) {
      line += `；上期 ${fmt2(b.sum)} 元（${b.n} 笔）；${delta(a.sum, b.sum)}`;
      if (a.n + b.n >= 3 && Math.abs(a.sum - b.sum) >= 0.005) {
        const avg = (a.sum + b.sum) / (a.n + b.n);
        if (Math.abs(a.sum - b.sum) / avg >= 1) {
          line += `；差额约合 ${(Math.abs(a.sum - b.sum) / avg).toFixed(1)} 笔该类的平均消费（两期平均每笔 ${fmt2(avg)} 元）`;
        }
      }
    } else if (a.n) {
      line += `；平均每笔 ${fmt2(a.sum / a.n)} 元`;
    }
    S.add(`${line}。`);
  }
}

function bandsSection(S, cur, prev, w, dailyOnly) {
  const sum = total(cur);
  S.section(`财务·单笔金额分档（判断「少数大额」还是「多笔小额」${dailyOnly ? "；剔除项目" : ""}）`);
  for (const [lo, hi, name] of [[0, 50, "50 元以下"], [50, 200, "50–200 元"], [200, 1000, "200–1000 元"], [1000, Infinity, "1000 元及以上"]]) {
    const xs = cur.filter((r) => r.amount >= lo && r.amount < hi);
    let line = `本期单笔${name}：${xs.length} 笔，合计 ${fmt2(total(xs))} 元，占${dailyOnly ? "日常" : "本期"}支出 ${sum ? ((total(xs) / sum) * 100).toFixed(1) : "0.0"}%`;
    if (w.hasPrev) {
      const ys = prev.filter((r) => r.amount >= lo && r.amount < hi);
      line += `；上期 ${ys.length} 笔，合计 ${fmt2(total(ys))} 元`;
    }
    S.add(`${line}。`);
  }
}

const isCJK = (t) => /[\u4e00-\u9fff]/.test(t);

/** 备注里跨条出现的同一个词（人名/事项）归并；过滤系统标签与过长短词 */
function tokenSection(S, scope, scopeName, scopeTotal) {
  const stats = new Map();
  for (const r of scope) {
    const note = (r.text || "").trim();
    for (const t of new Set(note.split(/\s+/))) {
      if (!t || t.length > (isCJK(t) ? 6 : 12) || t.includes("自动") || /^[\d.]+$/.test(t)) continue;
      const s = stats.get(t) ?? { n: 0, sum: 0, notes: new Set(), items: [] };
      s.n += 1;
      s.sum += Number(r.amount) || 0;
      s.notes.add(note);
      s.items.push(r);
      stats.set(t, s);
    }
  }
  const picked = [...stats.entries()].filter(([, s]) => s.n >= 2 && s.notes.size >= 2).sort((a, b) => b[1].sum - a[1].sum).slice(0, 6);
  if (!picked.length) return;
  S.section(`财务·备注里反复出现的人或事（${scopeName}；不同备注里出现同一个词就归到一起）`);
  for (const [t, s] of picked) {
    const items = s.items.sort((a, b) => a.t - b.t).map((r) => `${md(r.t)}「${r.text || ""}」${fmt2(r.amount)} 元（${r.category}）`).join("、");
    S.add(`「${t}」：${s.n} 笔，合计 ${fmt2(s.sum)} 元，占${scopeName}支出 ${scopeTotal ? ((s.sum / scopeTotal) * 100).toFixed(1) : "0.0"}%：${items}。`);
  }
}

function projectSection(S, snapshot, rows) {
  const projs = new Map();
  for (const r of rows) {
    if (isProj(r) && expense(r)) {
      const list = projs.get(r.project) ?? [];
      list.push(r);
      projs.set(r.project, list);
    }
  }
  for (const [p, ex] of projs) {
    ex.sort((a, b) => a.t - b.t);
    const tot = total(ex);
    S.section(`财务·项目「${p}」（快照内全部记录，不限本期）`);
    S.add(`项目「${p}」：支出合计 ${fmt2(tot)} 元，共 ${ex.length} 笔，记录日期从 ${ymd(ex[0].t)} 到 ${ymd(ex[ex.length - 1].t)}。`);
    for (const [c, v] of [...byCat(ex).entries()].sort((a, b) => b[1].sum - a[1].sum)) {
      S.add(`项目「${p}」分类 ${c}：${fmt2(v.sum)} 元（${v.n} 笔，占该项目 ${tot ? ((v.sum / tot) * 100).toFixed(1) : "0.0"}%）。`);
    }
    for (const r of [...ex].sort((a, b) => b.amount - a.amount).slice(0, 8)) {
      S.add(`项目「${p}」大额：${ymd(r.t)} ${fmt2(r.amount)} 元，${r.category}，「${r.text || "无"}」。`);
    }
    const daily = new Map();
    for (const r of ex) daily.set(ymd(r.t), (daily.get(ymd(r.t)) ?? 0) + r.amount);
    S.add(`项目「${p}」花钱最多的 5 天：${[...daily.entries()].sort((a, b) => b[1] - a[1]).slice(0, 5).map(([d, v]) => `${d.slice(5)} ${fmt2(v)} 元`).join("；")}。`);
    tokenSection(S, ex, `项目「${p}」`, tot);
    const hist = monthlyDailySpend(snapshot, rows);
    const full = hist.filter((h) => h.full).map((h) => h.sum);
    if (full.length >= 2) {
      S.add(`项目「${p}」的花费约等于 ${(tot / median(full)).toFixed(1)} 个月的日常支出（按过去 ${full.length} 个完整自然月剔除项目后日常支出的中位数 ${fmt2(median(full))} 元）。`);
    }
  }
}

function monthlyDailySpend(snapshot, rows) {
  return monthSpans(snapshot).map((s) => ({
    label: s.label,
    full: s.full,
    sum: total(rows.filter((r) => expense(r) && !isProj(r) && r.t >= s.start && r.t < s.end)),
  }));
}

function fixedLargeCategories(spans, rows) {
  const cnt = new Map();
  for (const s of spans.filter((s) => s.full)) {
    for (const c of new Set(rows.filter((r) => expense(r) && !isProj(r) && r.t >= s.start && r.t < s.end && r.amount >= 1000).map((r) => r.category))) {
      cnt.set(c, (cnt.get(c) ?? 0) + 1);
    }
  }
  return [...cnt.entries()].filter(([, k]) => k >= 3).map(([c]) => c);
}

function historySection(S, snapshot, rows, w) {
  // 开始记账前的月份不算「花了 0 元」：月初 3 天内已有账单才算覆盖
  const covered = (s) => Number.isFinite(w.firstFinMs) && s.start >= w.firstFinMs - 3 * 86400_000;
  const spans = monthSpans(snapshot).filter(covered);
  const hist = monthlyDailySpend(snapshot, rows).filter((h, i) => covered(monthSpans(snapshot)[i]));
  const full = hist.filter((h) => h.full);
  if (full.length < 2) return null;
  const fixed = fixedLargeCategories(spans, rows);
  S.section("财务·个人历史（自然月，剔除项目后的日常支出）");
  const before = monthSpans(snapshot).filter((s) => !covered(s));
  if (before.length) S.note(`${before.map((s) => s.label).join("、")}：没有完整的记账记录，不参与下面的比较`);
  for (const s of spans) {
    const xs = rows.filter((r) => expense(r) && !isProj(r) && r.t >= s.start && r.t < s.end);
    const big = xs.filter((r) => r.amount >= 1000 && !fixed.includes(r.category)).sort((a, b) => b.amount - a.amount);
    S.add(`${s.label}日常支出 ${fmt2(total(xs))} 元${big.length ? `，其中单笔 1000 元以上的非固定大额：${big.map((r) => `${r.category}「${r.text || "无备注"}」${fmt2(r.amount)} 元`).join("、")}` : ""}。`);
  }
  if (fixed.length) {
    S.note(`每月固定出现的大额分类（不算非固定大额）：${fixed.join("、")}`);
    for (const c of fixed) {
      const items = rows.filter((r) => expense(r) && !isProj(r) && r.category === c && r.amount >= 1000).sort((a, b) => a.t - b.t);
      const amts = new Set(items.map((r) => Math.round(r.amount * 100) / 100));
      const notes = new Set(items.map((r) => (r.text || "").trim()).filter(Boolean));
      let line = `固定大额·${c}：${items.length} 笔，${amts.size === 1 ? `每笔都是 ${fmt2(items[0].amount)} 元` : `金额 ${[...amts].sort((a, b) => a - b).map(fmt2).join("、")} 元`}，从 ${md(items[0].t)} 到 ${md(items[items.length - 1].t)} 大约每月一笔${notes.size ? `，备注「${[...notes].join("」「")}」` : ""}`;
      if (amts.size === 1 && items.length >= 3) line += "；每月同一金额，像是分期或固定订阅，不是一次性购买";
      S.add(`${line}。`);
    }
  }
  const vals = full.map((h) => h.sum);
  const lo = full.reduce((a, b) => (b.sum < a.sum ? b : a));
  const hi = full.reduce((a, b) => (b.sum > a.sum ? b : a));
  S.add(`过去 ${full.length} 个完整自然月，日常支出月均 ${fmt2(mean(vals))} 元、中位数 ${fmt2(median(vals))} 元；最低是${lo.label} ${fmt2(lo.sum)} 元，最高是${hi.label} ${fmt2(hi.sum)} 元（偏高的月份多半有非固定大额，见上）。`);
  if (w.hasPrev) {
    const curSum = total(rows.filter((r) => expense(r) && !isProj(r) && inWin(r.t, w.startMs, w.endMs)));
    const rank = 1 + vals.filter((v) => v < curSum).length;
    S.add(`本期（约 ${Math.round((w.endMs - w.startMs) / 86400_000)} 天）日常支出 ${fmt2(curSum)} 元，比这 ${full.length} 个月的中位数${delta(curSum, median(vals))}；和这 ${full.length} 个月放在一起从低到高排第 ${rank}。`);
  }
  return fixed;
}

function habitRows(snapshot) {
  const rawByKey = new Map();
  const nameToKeys = new Map();
  for (const r of snapshot?.datasets?.["habit.daily"]?.rows ?? []) {
    const baseName = String(r?.habit ?? r?.name ?? "").trim();
    if (!r?.occurredAt || !baseName) continue;
    const t = Date.parse(r.occurredAt);
    if (!Number.isFinite(t)) continue;
    const inferredType = r.type ?? (r.unit ? "count" : "check");
    const statusTag = r.archived ? "archived" : (r.status || "active");
    const stableKey = r.habitId ?? r.habitID ?? `${baseName}::${statusTag}::${r.unit || ""}::${r.frequency || ""}`;
    const list = rawByKey.get(stableKey) ?? [];
    list.push({ ...r, habit: baseName, type: inferredType, t });
    rawByKey.set(stableKey, list);
    if (!nameToKeys.has(baseName)) nameToKeys.set(baseName, new Set());
    nameToKeys.get(baseName).add(stableKey);
  }
  const by = new Map();
  for (const [stableKey, list] of rawByKey.entries()) {
    list.sort((a, b) => a.t - b.t);
    const first = list[0];
    const isDuplicateName = (nameToKeys.get(first.habit)?.size ?? 0) > 1;
    const displayName = isDuplicateName
      ? `「${first.habit}」（${first.archived ? "已归档" : "活跃"}${first.unit ? `·${first.unit}` : ""}·${stableKey}）`
      : first.habit;
    by.set(displayName, list);
  }
  return by;
}

function habitSection(S, snapshot, w, rows, skipCurrent) {
  const by = habitRows(snapshot);
  if (!by.size) return;
  if (!skipCurrent) {
    S.section("习惯（「完成」= 当天有打卡；计数型给数量；测量型给测量值）");
    for (const [name, rs] of by) {
      const h = rs[0];
      const cur = rs.filter((r) => inWin(r.t, w.startMs, w.endMs));
      const prev = w.hasPrev ? rs.filter((r) => inWin(r.t, w.prevStartMs, w.startMs - 1)) : [];
      const days = (w.endMs - w.startMs) / 86400_000;
      if (h.type === "check") {
        const d = cur.filter((r) => r.value > 0).length;
        const p = prev.filter((r) => r.value > 0).length;
        S.add(`${name}（打卡型，目标 ${h.goal}）：本期完成 ${d} 天，约每周 ${((d * 7) / days).toFixed(1)} 次${w.hasPrev ? `；上期完成 ${p} 天，约每周 ${((p * 7) / days).toFixed(1)} 次；完成天数${delta(d, p, "天", 0)}` : ""}。`);
      } else if (h.type === "count") {
        const tw = cur.reduce((a, r) => a + (r.value || 0), 0);
        const tp = prev.reduce((a, r) => a + (r.value || 0), 0);
        const over = cur.filter((r) => h.goal && r.value > h.goal).length;
        S.add(`${name}（计数型，${h.polarity === "negative" ? "每日上限" : "每日目标"} ${h.goal} ${h.unit || ""}）：本期累计 ${g(tw)} ${h.unit || ""}，日均 ${(tw / days).toFixed(1)} ${h.unit || ""}，超过上限 ${over} 天${w.hasPrev ? `；上期累计 ${g(tp)} ${h.unit || ""}，日均 ${(tp / days).toFixed(1)} ${h.unit || ""}，超过上限 ${prev.filter((r) => h.goal && r.value > h.goal).length} 天` : ""}。`);
        if (h.polarity === "negative") quitJuxtapose(S, name, cur, tw, rows, w, h);
        overGoalDays(S, name, cur, rows, h);
      } else if (h.type === "measure") {
        const mv = cur.filter((r) => typeof r.value === "number" && r.value > 0).map((r) => r.value);
        const mp = prev.filter((r) => typeof r.value === "number" && r.value > 0).map((r) => r.value);
        S.add(`${name}（测量型，单位 ${h.unit || "无"}）：本期测量 ${mv.length} 次${mv.length ? `，均值 ${mean(mv).toFixed(2)}，最近一次 ${g(mv[mv.length - 1])}` : "（无测量记录）"}${w.hasPrev ? `；上期测量 ${mp.length} 次${mp.length ? `，均值 ${mean(mp).toFixed(2)}` : "（无测量记录）"}` : ""}。`);
      }
    }
  }
  const spans = monthSpans(snapshot);
  S.section("习惯·个人历史（快照全部记录，按自然月）");
  for (const [name, rs] of by) {
    const parts = [];
    for (const s of spans) {
      const xs = rs.filter((r) => r.t >= s.start && r.t < s.end);
      if (!xs.length) continue;
      if (xs[0].type === "check") parts.push(`${s.label} 完成 ${xs.filter((r) => r.value > 0).length} 天`);
      else if (xs[0].type === "count") parts.push(`${s.label} 日均 ${(xs.reduce((a, r) => a + (r.value || 0), 0) / Math.max((s.end - s.start) / 86400_000, 1)).toFixed(1)} ${xs[0].unit || ""}`);
      else {
        const mv = xs.filter((r) => r.value > 0).map((r) => r.value);
        if (mv.length) parts.push(`${s.label} 均值 ${mean(mv).toFixed(2)} ${xs[0].unit || ""}`);
      }
    }
    if (parts.length) S.add(`${name}按月：${parts.join("；")}。`);
  }
  const genDay = localDate(w.genMs);
  const yesterdayEnd = Date.UTC(genDay.getUTCFullYear(), genDay.getUTCMonth(), genDay.getUTCDate()) - getActiveTzOffsetMs() - 1;
  for (const [name, rs] of by) {
    if (rs[0].type !== "check") {
      if (rs[0].type === "count") {
        const wd = new Map();
        for (const r of rs) {
          const k = localDate(r.t).getUTCDay();
          wd.set(k, [...(wd.get(k) ?? []), r.value || 0]);
        }
        const goal = rs[0].goal;
        S.add(`${name}：按星期的日均数量 ${WD.map((n, i) => wd.has(i) ? `${n} ${mean(wd.get(i)).toFixed(1)}` : null).filter(Boolean).join("、")}；超过每日上限 ${goal} 的天数按星期 ${WD.map((n, i) => `${n} ${(wd.get(i) ?? []).filter((v) => goal && v > goal).length}`).join("、")}。`);
      }
      continue;
    }
    const done = rs.filter((r) => r.value > 0).map((r) => r.t);
    if (done.length < 4) {
      S.add(`${name}：快照内只完成 ${done.length} 次，样本太少，不能判断中断和恢复的规律。`);
      continue;
    }
    const wdCnt = new Map();
    for (const t of done) wdCnt.set(localDate(t).getUTCDay(), (wdCnt.get(localDate(t).getUTCDay()) ?? 0) + 1);
    const maxWd = Math.max(...wdCnt.values());
    S.add(`${name}：快照内完成 ${done.length} 次；完成次数按星期 ${WD.map((n, i) => `${n} ${wdCnt.get(i) ?? 0}`).join("、")}，最多的是${WD.filter((_, i) => wdCnt.get(i) === maxWd).join("、")}。`);
    const last = done[done.length - 1];
    const missedDays = Math.floor((yesterdayEnd - last) / 86400_000);
    if (missedDays < 2) {
      S.add(`${name}：最近一次完成是 ${md(last)}（${weekday(last)}），目前没有中断。`);
      continue;
    }
    const gaps = [];
    for (let i = 1; i < done.length; i += 1) {
      const gapDays = Math.floor((done[i] - done[i - 1]) / 86400_000) - 1;
      if (gapDays >= 4) gaps.push({ days: gapDays, resume: done[i] });
    }
    let line = `${name}：最近一次完成是 ${md(last)}（${weekday(last)}），之后到昨天已有 ${missedDays} 天没有完成（今天不算）`;
    if (gaps.length) {
      const lens = gaps.map((x) => x.days);
      const rCnt = new Map();
      for (const x of gaps) rCnt.set(localDate(x.resume).getUTCDay(), (rCnt.get(localDate(x.resume).getUTCDay()) ?? 0) + 1);
      const topR = Math.max(...rCnt.values());
      line += `；过去中断 4 天以上共 ${gaps.length} 次，中断天数中位数 ${median(lens)} 天、最长 ${Math.max(...lens)} 天，其中比这次更长的有 ${lens.filter((d) => d > missedDays).length} 次；中断后恢复的那天最常见的是${WD.filter((_, i) => rCnt.get(i) === topR).join("、")}（${gaps.length} 次里有 ${topR} 次）`;
    }
    S.add(`${line}。`);
  }
}

/** 计数型习惯超标的日子 + 同日较大支出（≥100 元）并列，只并列不推算 */
function overGoalDays(S, name, cur, rows, h) {
  if (!h.goal) return;
  const days = cur.filter((r) => r.value > h.goal).sort((a, b) => a.t - b.t);
  if (!days.length || days.length > 8) return;
  const parts = days.map((d) => {
    const key = ymd(d.t);
    const same = rows.filter((r) => expense(r) && ymd(r.t) === key && r.amount >= 100).sort((a, b) => b.amount - a.amount).slice(0, 2);
    const spend = same.length ? `，当天较大支出：${same.map((r) => `${r.text || r.category} ${fmt2(r.amount)} 元`).join("、")}` : "";
    return `${md(d.t)}（${weekday(d.t)}，${g(d.value)} ${h.unit || ""}${spend}）`;
  });
  S.add(`${name}本期超过上限的日子：${parts.join("、")}。同一天的支出只并列，不推算原因。`);
}

/** 戒断类习惯与相关消费并列（只并列不推算） */
function quitJuxtapose(S, name, cur, tw, rows, w, h) {
  const kw = name.replace(/^[戒少不控减]/, "");
  if (!kw) return;
  const related = rows.filter((r) => expense(r) && inWin(r.t, w.startMs, w.endMs) && (r.category || "").includes(kw) || (r.text || "").includes(kw) && expense(r) && inWin(r.t, w.startMs, w.endMs));
  if (!related.length) return;
  const shown = related.sort((a, b) => a.t - b.t).slice(-8);
  S.add(`${name}与相关消费并列（分类或备注含「${kw}」，只并列不推算）：本期记录累计 ${g(tw)} ${h.unit || ""}；同期相关消费 ${related.length} 笔，合计 ${fmt2(total(related))} 元（${related.length > 8 ? "最近 8 笔：" : ""}${shown.map((r) => `${md(r.t)} ${fmt2(r.amount)} 元（${r.category}${r.text ? `，「${r.text}」` : ""}）`).join("、")}）。每笔买了多少，账单里没有记。`);
}

function counterSection(S, snapshot, w, selectedDomains = null) {
  const spans = monthSpans(snapshot);
  const specs = [
    ["task", "task.daily", "任务", "个", true],
    ["thought", "thought.daily", "想法记录", "条", false],
  ];
  for (const [domain, dataset, title, unit, isTask] of specs) {
    if (selectedDomains && !selectedDomains.has(domain)) continue;
    const rows = (snapshot?.datasets?.[dataset]?.rows ?? [])
      .map((r) => ({ ...r, t: Date.parse(r.occurredAt) }))
      .filter((r) => Number.isFinite(r.t));
    if (!rows.length) continue;
    S.section(title);
    const cur = rows.filter((r) => inWin(r.t, w.startMs, w.endMs));
    const prev = w.hasPrev ? rows.filter((r) => inWin(r.t, w.prevStartMs, w.startMs - 1)) : [];
    const n = cur.reduce((a, r) => a + (r.value || 0), 0);
    const d = cur.filter((r) => r.value > 0).length;
    let line = `本期${isTask ? "完成任务" : "记录想法"} ${g(n)} ${unit}，分布在 ${d} 天`;
    if (isTask) line += `（其中高优先级 ${g(cur.reduce((a, r) => a + (r.highPriorityValue || 0), 0))} 个）`;
    if (w.hasPrev) {
      const np = prev.reduce((a, r) => a + (r.value || 0), 0);
      const dp = prev.filter((r) => r.value > 0).length;
      line += `；上期 ${g(np)} ${unit}，分布在 ${dp} 天；${delta(n, np, unit, 0)}`;
    }
    S.add(`${line}。${isTask ? "任务内容不在数据里，原因不能判断。" : "想法正文不在数据里，主题和原因不能判断。"}`);
    S.add(`${title}按月：${spans.map((s) => `${s.label} ${g(rows.filter((r) => r.t >= s.start && r.t < s.end).reduce((a, r) => a + (r.value || 0), 0))} ${unit}`).join("；")}。`);
  }
}

function pearson(xs, ys) {
  const n = xs.length;
  const mx = mean(xs);
  const my = mean(ys);
  let cov = 0;
  let vx = 0;
  let vy = 0;
  for (let i = 0; i < n; i += 1) {
    cov += (xs[i] - mx) * (ys[i] - my);
    vx += (xs[i] - mx) ** 2;
    vy += (ys[i] - my) ** 2;
  }
  return vx <= 0 || vy <= 0 ? null : cov / (Math.sqrt(vx) * Math.sqrt(vy));
}

/** 与 iOS 生活体检台账同口径：按天对齐、对齐≥10 天、|r|≥0.35、Top3 */
function comovementSection(S, snapshot, w) {
  const dayKey = (t) => ymd(t);
  const spend = new Map();
  for (const r of financeRows(snapshot)) {
    if (expense(r) && inWin(r.t, w.startMs, w.endMs)) spend.set(dayKey(r.t), (spend.get(dayKey(r.t)) ?? 0) + r.amount);
  }
  const seriesOf = (dataset, pick) => {
    const m = new Map();
    for (const r of snapshot?.datasets?.[dataset]?.rows ?? []) {
      const t = Date.parse(r.occurredAt);
      if (Number.isFinite(t) && inWin(t, w.startMs, w.endMs)) {
        const k = dayKey(t);
        const v = pick(r);
        if (v != null) m.set(k, (m.get(k) ?? 0) + v);
      }
    }
    return m;
  };
  const tasks = seriesOf("task.daily", (r) => r.value);
  const thoughts = seriesOf("thought.daily", (r) => r.value);
  const met = new Map();
  for (const [, rs] of habitRows(snapshot)) {
    if (rs[0].type !== "check" || rs[0].polarity !== "positive") continue;
    for (const r of rs) {
      if (r.value > 0 && inWin(r.t, w.startMs, w.endMs)) {
        const k = dayKey(r.t);
        met.set(k, (met.get(k) ?? 0) + 1);
      }
    }
  }
  const sleepHours = seriesOf("health.sleep", (r) => (typeof r.value === "number" ? r.value : null));
  const bedtime = seriesOf("health.sleep", (r) => (typeof r.bedtimeMinutes === "number" ? fromSix(r.bedtimeMinutes) : null));
  const steps = seriesOf("health.steps", (r) => (typeof r.value === "number" ? r.value : null));
  const series = [["每日支出", spend], ["完成任务数", tasks], ["想法条数", thoughts], ["达标习惯数", met], ["睡眠时长", sleepHours], ["入睡时间（越大越晚）", bedtime], ["步数", steps]].filter(([, m]) => m.size >= 10);
  const hasHealth = Boolean(snapshot?.datasets?.["health.sleep"]?.rows?.length || snapshot?.datasets?.["health.steps"]?.rows?.length);
  S.section("一起变化检查（按天对齐）");
  if (!series.length) {
    S.add("检查范围：本期各领域按天记录不足 10 天，做不了按天对齐的同步变化检查。");
  } else {
    S.add(`检查范围：本期内${series.map(([n]) => n).join("、")}两两之间按天对齐的同步变化（至少对齐 10 天、相关系数绝对值达到 0.35 才算）。${hasHealth ? "" : "睡眠、步数本次没有数据，没参与。"}`);
  }
  const found = [];
  for (let i = 0; i < series.length; i += 1) {
    for (let j = i + 1; j < series.length; j += 1) {
      const keys = [...series[i][1].keys()].filter((k) => series[j][1].has(k));
      if (keys.length < 10) continue;
      const r = pearson(keys.map((k) => series[i][1].get(k)), keys.map((k) => series[j][1].get(k)));
      if (r != null && Math.abs(r) >= 0.35) found.push({ a: series[i][0], b: series[j][0], r, n: keys.length });
    }
  }
  if (found.length) {
    for (const f of found.sort((x, y) => Math.abs(y.r) - Math.abs(x.r)).slice(0, 3)) {
      S.add(`${f.a} 与 ${f.b}：相关系数 ${f.r >= 0 ? "+" : "-"}${Math.abs(f.r).toFixed(2)}，对齐 ${f.n} 天（${f.r > 0 ? "同向" : "反向"}变化，只代表同时发生，不代表因果）。`);
    }
  } else {
    S.add("结果：本期没有发现达到标准的「一起变化」。");
  }
}

// bedtimeMinutes = 当地零点起的分钟数；以 18:00 为起点展开后再平均，避免 23:50 与 00:10 平均成正午
const fromSix = (m) => (m - 1080 + 1440) % 1440;
const clock = (x) => { const m = (x + 1080) % 1440; return `${String(Math.floor(m / 60)).padStart(2, "0")}:${String(Math.round(m % 60)).padStart(2, "0")}`; };

function bedtimeLine(S, cur, prev) {
  const bt = (rs) => rs.filter((r) => typeof r.bedtimeMinutes === "number").map((r) => fromSix(r.bedtimeMinutes));
  const c = bt(cur);
  if (c.length < 5) return;
  const p = bt(prev);
  const afterMidnight = c.filter((x) => x >= 360).length;
  let line = `入睡时间：本期平均 ${clock(mean(c))}（${c.length} 晚），零点以后才入睡的有 ${afterMidnight} 晚`;
  if (p.length >= 5) {
    const diff = Math.round(mean(c) - mean(p));
    line += `；上期平均 ${clock(mean(p))}（${p.length} 晚）；${diff === 0 ? "基本持平" : diff > 0 ? `推迟了约 ${diff} 分钟` : `提前了约 ${-diff} 分钟`}`;
  }
  S.add(`${line}。`);
}

function healthSection(S, snapshot, w) {
  const sleep = (snapshot?.datasets?.["health.sleep"]?.rows ?? [])
    .map((r) => ({ ...r, t: Date.parse(r.occurredAt) }))
    .filter((r) => Number.isFinite(r.t) && typeof r.value === "number");
  if (sleep.length) {
    const cur = sleep.filter((r) => inWin(r.t, w.startMs, w.endMs));
    const prev = w.hasPrev ? sleep.filter((r) => inWin(r.t, w.prevStartMs, w.startMs - 1)) : [];
    const vals = cur.map((r) => r.value);
    if (vals.length) {
      S.section("健康·睡眠（时长单位小时；结构字段缺失代表设备没记录，不是 0）");
      S.add(`本期睡眠日均 ${mean(vals).toFixed(1)} 小时，共 ${vals.length} 晚；最短 ${Math.min(...vals).toFixed(1)} 小时、最长 ${Math.max(...vals).toFixed(1)} 小时，不足 6 小时 ${vals.filter((v) => v < 6).length} 晚。`);
      if (prev.length) S.add(`上期日均 ${mean(prev.map((r) => r.value)).toFixed(1)} 小时（${prev.length} 晚）；${delta(mean(vals), mean(prev.map((r) => r.value)), "小时", 1)}。`);
      bedtimeLine(S, cur, prev);
      const withStage = cur.filter((r) => typeof r.deepHours === "number");
      if (withStage.length) {
        S.add(`睡眠结构（${withStage.length} 晚有阶段数据）：深睡日均 ${mean(withStage.map((r) => r.deepHours)).toFixed(1)} 小时、REM 日均 ${mean(withStage.map((r) => r.remHours)).toFixed(1)} 小时${cur.some((r) => typeof r.efficiency === "number") ? `，睡眠效率均值 ${mean(cur.filter((r) => typeof r.efficiency === "number").map((r) => r.efficiency)).toFixed(0)}` : ""}。只能评估时长与结构，不做睡眠质量的医学判断。`);
      } else {
        S.add("本期没有睡眠阶段数据（需要佩戴手表等设备），只能评估时长，不能判断睡眠质量。");
      }
    }
  }
  const steps = (snapshot?.datasets?.["health.steps"]?.rows ?? [])
    .map((r) => ({ ...r, t: Date.parse(r.occurredAt) }))
    .filter((r) => Number.isFinite(r.t) && typeof r.value === "number");
  if (steps.length) {
    const cur = steps.filter((r) => inWin(r.t, w.startMs, w.endMs));
    const prev = w.hasPrev ? steps.filter((r) => inWin(r.t, w.prevStartMs, w.startMs - 1)) : [];
    if (cur.length) {
      S.add(`本期步数日均 ${Math.round(mean(cur.map((r) => r.value)))} 步（${cur.length} 天）${prev.length ? `；上期日均 ${Math.round(mean(prev.map((r) => r.value)))} 步` : ""}。`);
    }
  }
}

function priorityCalibrationSection(S, summary, snapshot) {
  if (!summary || typeof summary !== "object") return null;
  const windowDays = Number(summary.windowDays) || 90;
  const activeDays = Number(summary.activeRecordDays) || 0;
  const goals = Array.isArray(summary.activeGoals) ? summary.activeGoals : [];
  const cats = Array.isArray(summary.topExpenseCategories) ? summary.topExpenseCategories : [];
  const projs = Array.isArray(summary.topExpenseProjects) ? summary.topExpenseProjects : [];
  const tasks = Array.isArray(summary.topCompletedTaskContexts) ? summary.topCompletedTaskContexts : [];
  const thoughts = Number(summary.thoughtCountInWindow) || 0;

  S.section("重心与言行偏差校准（主观目标 vs 客观投入）");
  if (activeDays < 14) {
    S.add(`样本覆盖不足：近 ${windowDays} 天仅 ${activeDays} 天有记录（不足 14 天门槛），暂不足以判断长期重心偏移或言行偏差；只能陈述已记录的客观事实，严禁推导价值权重排序或编造偏差结论。`);
  } else {
    S.add(`有效记录覆盖：近 ${windowDays} 天共有 ${activeDays} 天留下记录。`);
  }

  if (goals.length) {
    for (const goal of goals.slice(0, 8)) {
      const pct = typeof goal.progressPercent === "number" ? `，当前进度 ${goal.progressPercent}%` : "";
      S.add(`进行中目标「${goal.title}」（${goal.domain || "其他"}）：已创建 ${goal.createdDaysAgo} 天，距最近推进已停滞 ${goal.stagnantDays} 天${pct}；近 ${windowDays} 天完成关联任务 ${goal.linkedTasksDoneInWindow} 项、关联习惯记录 ${goal.linkedHabitsDaysInWindow} 天。`);
    }
  } else {
    S.add("当前没有处于进行中的目标。");
  }

  if (cats.length) {
    const catText = cats
      .map((c) => `${c.name} ${fmt2(Number(c.amount) || 0)} 元（${c.count} 笔，占 ${c.sharePercent}%）`)
      .join("；");
    S.add(`近 ${windowDays} 天支出占比最高的分类：${catText}。`);
  }
  if (projs.length) {
    const projText = projs
      .map((p) => `${p.name} ${fmt2(Number(p.amount) || 0)} 元（${p.count} 笔）`)
      .join("；");
    S.add(`近 ${windowDays} 天支出最高的财务项目：${projText}。`);
  }
  if (tasks.length) {
    S.add(`近 ${windowDays} 天已完成任务集中在：${tasks.join("、")}。`);
  }
  S.add(`近 ${windowDays} 天共写下 ${thoughts} 条想法。`);

  return {
    windowDays,
    activeDays,
    sparse: activeDays < 14,
    hasGoals: goals.length > 0,
    scenarioID: snapshot?.answerTask?.scenarioID ?? null,
  };
}

function contextSection(S, snapshot, rows, scope) {
  const datasets = snapshot?.datasets ?? {};
  const allow = (d) => !scope || scope.domains.has(d);
  const isAll = !scope || scope.isAll;
  const lines = [];
  const notes = [];

  if (allow("health") && !Object.keys(datasets).some((k) => k.startsWith("health."))) {
    lines.push("睡眠、步数等健康数据：本次快照没有记录，不能判断。");
  }
  if (allow("goal")) {
    const hasGoalFacts = Boolean(snapshot?.goalReview) || Boolean(snapshot?.priorityCalibrationSummary?.activeGoals?.length);
    if (!hasGoalFacts) {
      lines.push("目标进度：快照里没有目标进度记录，不能判断。");
    }
  }
  if (allow("finance")) {
    lines.push("预算：快照里没有预算数据，不能说超预算或达成预算。");
    const midnightManual = rows.filter((r) => !isFixed(r) && r.occurredAt.slice(11, 16) === "00:00").length;
    const fixedRows = rows.filter(isFixed);
    if (rows.length) {
      const manualShare = Math.round((midnightManual / rows.length) * 100);
      if (manualShare >= 5) lines.push(`账单里 ${manualShare}% 的记录时刻是 00:00 整（手动补记的默认时刻），不能据此判断几点花的钱。`);
      if (fixedRows.length) {
        const fixedShare = Math.round((fixedRows.length / rows.length) * 100);
        lines.push(`另有 ${fixedShare}% 的账单是固定支出的自动记账（房租、订阅这类周期扣款），不是你手动补记的，时段分析已把它们单独排除。`);
      }
    }
  }
  if (isAll) {
    for (const r of (datasets["anniversary.events"]?.rows ?? []).slice(0, 3)) {
      if (r.title) lines.push(`纪念日：${r.title} 还有 ${r.daysUntil} 天（${String(r.occurredAt).slice(0, 10)}）。`);
    }
    const insights = (datasets["insight.records"]?.rows ?? []).slice(0, 6);
    if (insights.length) {
      notes.push(`Holo 近期写过的回放标题（背景，不含新数字）：${insights.map((r) => `${String(r.occurredAt).slice(5, 10)}「${r.title}」`).join("；")}`);
    }
  }

  if (!lines.length && !notes.length) return;
  S.section("其他背景与口径");
  for (const line of lines) S.add(line);
  for (const note of notes) S.note(note);
}

/** 目标复盘：habit.daily 只保留目标关联的习惯（快照按数据集装载，会带进无关习惯） */
function scopeSnapshotToGoal(snapshot, relatedHabitNames) {
  const habit = snapshot?.datasets?.["habit.daily"];
  if (!habit) return snapshot;
  return {
    ...snapshot,
    datasets: {
      ...snapshot.datasets,
      "habit.daily": { ...habit, rows: (habit.rows ?? []).filter((r) => relatedHabitNames.has(r.habit)) },
    },
  };
}

export function computeFactSheet(rawSnapshot) {
  return tzStorage.run(resolveTzOffsetMs(rawSnapshot), () => {
  const w = resolveAnalysisWindow(rawSnapshot);
  // 2026-11-20 报告改版：组件与事实同一次计算（目标复盘走目标组件，其余走通用组件）
  const goal = rawSnapshot?.goalReview ? computeGoalComponents(rawSnapshot, w) : null;
  const snapshot = goal ? scopeSnapshotToGoal(rawSnapshot, goal.relatedHabitNames) : rawSnapshot;
  const scope = goal
    ? { domains: new Set(ALL_ANALYSIS_DOMAINS), isAll: false, includeCrossDomain: false }
    : resolveSelectedDomains(snapshot);
  const S = new Sheet();
  S.header(`分析范围：${ymd(w.startMs)} ${localDate(w.startMs).toISOString().slice(11, 16)} 至 ${ymd(w.endMs)} ${localDate(w.endMs).toISOString().slice(11, 16)}（${w.label}，约 ${Math.round((w.endMs - w.startMs) / 86400_000)} 天）。${w.hasPrev ? `「上期」= 紧挨着的前一段同样长度：${ymd(w.prevStartMs)} 至 ${ymd(w.startMs - 1)}。` : "本题没有指定时间，范围是快照全部数据，不做上期对比。"}今天是 ${ymd(w.genMs)}（${weekday(w.genMs)}）。`);
  const rows = scope.domains.has("finance") ? financeRows(snapshot) : [];
  const firstFinMs = rows.length ? Math.min(...rows.map((r) => r.t)) : NaN;
  const noPrevRecords = w.hasPrev && rows.length > 0 && firstFinMs >= w.startMs;
  const wFin = { ...w, firstFinMs, noPrevRecords, hasPrev: w.hasPrev && !noPrevRecords };

  if (scope.domains.has("finance")) {
    financeSection(S, snapshot, rows, wFin);
    receiptLineItemSection(S, snapshot, rows, wFin);
    projectSection(S, snapshot, rows);
    historySection(S, snapshot, rows, wFin);
  }
  // 快照自带的 crossDomainCheckup/financeEvidenceLedger 台账刻意不进清单：
  // 台账按 29 天窗、清单按问句冻结窗，两套数字同页会让模型混用口径（评测实锤）；
  // 习惯的每周目标语义因此退化为按天折算，与实验验证配置一致。台账仍随快照留存。
  if (scope.domains.has("habit")) {
    habitSection(S, snapshot, w, rows, false);
  }
  if (scope.domains.has("task") || scope.domains.has("thought")) {
    counterSection(S, snapshot, w, scope.domains);
  }
  if (scope.includeCrossDomain && scope.domains.size >= 2) {
    comovementSection(S, snapshot, w);
  }
  if (scope.domains.has("health")) {
    healthSection(S, snapshot, w);
  }
  const priorityCalibration = (scope.isAll || scope.domains.has("goal"))
    ? priorityCalibrationSection(S, snapshot?.priorityCalibrationSummary, snapshot)
    : null;
  contextSection(S, snapshot, rows, scope);
  const comp = goal ?? computeGenericComponents(snapshot, wFin, { selectedDomains: scope.domains });
  if (comp.factLines.length) {
    S.section(goal ? "目标复盘（程序计算；报告会把这些数字画成组件，正文与组件同源）" : "图表数据（程序计算；报告会把这些数字画成组件，正文与组件同源）");
    for (const line of comp.factLines) S.add(line);
  }
  const domainList = [...scope.domains];
  // 账本逐日金额绑定：供数字核对做「日期 + 金额 + 业务角色」错绑检查（2026-12-28 全域可信度 P0 治理）。
  // 每笔区分 net（实付）/ gross（原价）/ refunded（退款），同时保留 values 兼容旧调用方。
  const financeRowBindings = rows
    .filter((r) => expense(r) && Number.isFinite(r.t))
    .map((r) => {
      const parts = ymd(r.t).split("-").map(Number);
      const net = Number(r.amount);
      const refunded = Number(r.refunded) || 0;
      const gross = refunded > 0 ? (Number(r.grossAmount) || (net + refunded)) : net;
      const values = [net];
      if (refunded > 0) values.push(gross, refunded);
      return { month: parts[1], day: parts[2], net, gross, refunded, values };
    });
  // 财务聚合角色白名单：供未点名具体日期时的月度/分类级「原价 vs 退款 vs 实付」角色核验
  const financeRoleSummary = (() => {
    const netSet = new Set();
    const grossSet = new Set();
    const refundSet = new Set();
    const addRoleVal = (set, v) => {
      const n = Number(v);
      if (Number.isFinite(n) && n > 0) set.add(Math.round(n * 100) / 100);
    };
    const expenseRows = rows.filter((r) => expense(r) && Number.isFinite(r.t));
    for (const r of expenseRows) {
      const net = Number(r.amount) || 0;
      const refunded = Number(r.refunded) || 0;
      const gross = refunded > 0 ? (Number(r.grossAmount) || (net + refunded)) : net;
      addRoleVal(netSet, net);
      addRoleVal(grossSet, gross);
      if (refunded > 0) addRoleVal(refundSet, refunded);
    }
    const collectBucket = (bucketRows) => {
      if (!bucketRows.length) return;
      let sumNet = 0;
      let sumGross = 0;
      let sumRefund = 0;
      for (const r of bucketRows) {
        const net = Number(r.amount) || 0;
        const refunded = Number(r.refunded) || 0;
        const gross = refunded > 0 ? (Number(r.grossAmount) || (net + refunded)) : net;
        sumNet += net;
        sumGross += gross;
        sumRefund += refunded;
      }
      addRoleVal(netSet, sumNet);
      addRoleVal(grossSet, sumGross);
      if (sumRefund > 0) addRoleVal(refundSet, sumRefund);
    };
    collectBucket(expenseRows);
    const curExp = expenseRows.filter((r) => inWin(r.t, wFin.startMs, wFin.endMs));
    collectBucket(curExp);
    const prevExp = wFin.hasPrev ? expenseRows.filter((r) => inWin(r.t, wFin.prevStartMs, wFin.startMs - 1)) : [];
    collectBucket(prevExp);
    const byCategory = new Map();
    for (const r of curExp) {
      const k = r.category || "未分类";
      if (!byCategory.has(k)) byCategory.set(k, []);
      byCategory.get(k).push(r);
    }
    for (const bucket of byCategory.values()) collectBucket(bucket);
    return {
      netValues: [...netSet],
      grossValues: [...grossSet],
      refundValues: [...refundSet],
      hasRefund: refundSet.size > 0,
    };
  })();
  // 非财务逐日指标绑定：供数字核对做「日期 + 睡眠/步数/习惯数值」错绑检查（2026-12-27 全局可信度统一改造）
  const metricRowBindings = [];
  const pushMetricBinding = (occurredAt, kind, value) => {
    const t = Date.parse(occurredAt);
    const n = Number(value);
    if (!Number.isFinite(t) || !Number.isFinite(n)) return;
    const parts = ymd(t).split("-").map(Number);
    metricRowBindings.push({ month: parts[1], day: parts[2], kind, values: [n] });
  };
  for (const r of snapshot?.datasets?.["health.sleep"]?.rows ?? []) pushMetricBinding(r.occurredAt, "sleep", r.value);
  for (const r of snapshot?.datasets?.["health.steps"]?.rows ?? []) pushMetricBinding(r.occurredAt, "steps", r.value);
  for (const r of snapshot?.datasets?.["habit.daily"]?.rows ?? []) {
    if (r.type === "count" || r.type === "measure") pushMetricBinding(r.occurredAt, "habit", r.value);
  }
  return {
    ...S.build(),
    financeRowBindings,
    financeRoleSummary,
    metricRowBindings,
    window: w,
    components: comp.components,
    goal: goal ? { title: goal.goalTitle, skeleton: goal.skeleton } : null,
    priorityCalibration,
    scope: {
      domains: domainList,
      isAll: scope.isAll,
      isSingleDomain: !goal && domainList.length === 1,
      includeCrossDomain: scope.includeCrossDomain,
    },
  };
  });
}
