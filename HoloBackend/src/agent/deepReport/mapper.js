// 深度报告 C 方案：结果映射——把 writer 的自由文本映射进现有 CloudResult 契约
// （旧版 App 直接渲染，零改动）。约束来自 iOS 渲染链实证：
// - 段落正文不能含 `_`、` = `、点分数据集前缀、`xx(`（整段会被 sanitize 掉）→ mapper 兜底清洗
// - 没有 markdown 渲染 → 列表/加粗记号一律剥掉，一段 = 一条 claim
// - reportStructure 仅当文本带 `## 小节标题` 时生成；结尾「数据说明：」段进 disclosureNotes
// - taskRange.label/start/end 必填（秒）；evidence 用 rows 形态携带事实清单（依据页可读）
import { stripNonStats, extractStats, extractCountedStats, statMatches } from "./numberCheck.js";

const FORBIDDEN_DOTTED = /(?:health|finance|habit|task|goal|thought|memory|insight|profile|conversation|dynamic)\.[a-zA-Z_][a-zA-Z0-9_.]*/gi;

const DOMAIN_PATTERNS = [
  ["finance", /财务|支出|消费|花钱|花费|花销|开销|钱包|收入|账单|记账|预算|存款|省钱|房租|退款|金额|笔均|买单|外卖|餐饮|咖啡|奶茶|购物|网购|红包|转账|元（|\d+(?:\.\d+)?\s*[元块]/],
  ["health", /健康|睡眠|睡觉|入睡|熬夜|早睡|失眠|睡得|睡了|睡不足|晚睡|零点前睡|深睡|浅睡|REM|步数|走路|运动|体征|心率|体重|站立|活动时长|醒来|起床|短夜|\d+\s*晚/],
  ["habit", /习惯|打卡|坚持|连续天数|戒烟|冥想|阅读打卡|健身/],
  ["task", /任务|待办|逾期|高优先级|日程/],
  ["thought", /想法|日记|随想|情绪记录|笔记/],
  ["goal", /目标|里程碑|重心校准|言行偏差/],
];

/** 从自然语言文本中识别涉及的领域集合 */
export function inferTextDomains(text) {
  const s = String(text ?? "");
  const out = new Set();
  for (const [domain, re] of DOMAIN_PATTERNS) {
    if (re.test(s)) out.add(domain);
  }
  return out;
}

/** 识别事实条目的所属领域（优先看 section 标题，跨领域段或习惯并列消费看具体事实文本） */
export function inferEntryDomains(entry) {
  const section = String(entry?.section ?? "");
  const text = String(entry?.text ?? "");
  const out = new Set();
  if (/^财务/.test(section)) return new Set(["finance"]);
  if (/^健康/.test(section)) return new Set(["health"]);
  if (/^习惯/.test(section)) {
    out.add("habit");
    if (/相关消费|\d+(?:\.\d+)?\s*元/.test(text)) out.add("finance");
    return out;
  }
  if (section === "任务") return new Set(["task"]);
  if (section === "想法记录") return new Set(["thought"]);
  if (/^目标复盘|^重心/.test(section)) {
    out.add("goal");
    for (const d of inferTextDomains(text)) out.add(d);
    return out;
  }
  // 「一起变化检查」「图表数据」「其他背景与口径」或无 section 的单测数据：按文本识别
  for (const d of inferTextDomains(text)) out.add(d);
  return out;
}

/** 粗粒度单位族：用于避免「7 晚 / 6 小时」按裸数字误撞「7 笔 / 6 元」 */
function unitFamily(unit) {
  const s = String(unit ?? "");
  if (/^(?:元|块|¥)/.test(s)) return "money";
  if (/^(?:小时|时)/.test(s)) return "hours";
  if (/^(?:分钟|分)/.test(s)) return "minutes";
  if (/^步/.test(s)) return "steps";
  if (/^(?:晚|夜)/.test(s)) return "nights";
  if (/^笔/.test(s)) return "tx_count";
  if (/^(?:%|％)/.test(s)) return "percent";
  return null;
}

function statsWithUnit(text) {
  const out = [];
  const stripped = stripNonStats(text);
  // 直接从去日期文本中提取「数字 + 紧跟单位」，补足 extractStats 不带后缀单位的盲区
  const re = /(\d{1,3}(?:,\d{3})+|\d+(?:\.\d+)?)\s*(万|千|[kK](?![a-zA-Z]))?\s*(元|块|小时|分钟|步|晚|夜|笔|次|天|个|条|%|％)?/g;
  for (const m of stripped.matchAll(re)) {
    let v = Number(m[1].replace(/,/g, ""));
    if (m[2] === "万") v *= 10000;
    else if (m[2] === "千" || m[2] === "k" || m[2] === "K") v *= 1000;
    if (!Number.isFinite(v)) continue;
    const hasDecimal = m[1].includes(".");
    if (v < 10 && !hasDecimal && !m[3]) continue;
    out.push({ value: v, family: unitFamily(m[3]) });
  }
  // 补充中文数字与计数提取，保持与 numberCheck 口径一致
  for (const s of [...extractStats(text, { decimals: true }), ...extractCountedStats(text)]) {
    const fam = unitFamily(String(s.raw ?? "").replace(/^[\d.,一二两三四五六七八九十百千万多余来几\s]+/, ""));
    if (!out.some((x) => Math.abs(x.value - s.value) < 1e-6 && x.family === fam)) {
      out.push({ value: s.value, family: fam });
    }
  }
  return out;
}

function hasIntersection(a, b) {
  for (const x of a) if (b.has(x)) return true;
  return false;
}

function isEntryAllowedForDomains(entryDomains, allowedDomains) {
  if (!allowedDomains || allowedDomains.size === 0) return true;
  if (!entryDomains || entryDomains.size === 0) return true;
  // 含财务标签的事实，除非问题/正文明确涉及财务，否则一律拦截（根治睡眠/健康报告带出财务依据）
  if (entryDomains.has("finance") && !allowedDomains.has("finance")) return false;
  return hasIntersection(entryDomains, allowedDomains);
}

/** 段落级清洗：剥掉会被 iOS sanitizer 整段干掉的记号 */
export function sanitizeParagraphText(text) {
  let out = String(text);
  out = out.replace(/\*\*/g, "").replace(/(?<!\w)__(?!\w)/g, "");
  // 「• 」开头的行保留（档案要求列表时，iOS 会按普通文本逐行渲染，视觉即要点行）；
  // markdown 的 - /* 前缀与编号前缀剥掉
  out = out.replace(/^\s*(?:[-*·]|\d+[.)、])\s+/, "");
  out = out.replace(FORBIDDEN_DOTTED, "数据");
  out = out.replace(/\s=\s/g, " 是 ");
  out = out.replace(/_/g, " ");
  out = out.replace(/([A-Za-z_]{2,})\(/g, "$1（");
  return out.replace(/[ \t]{2,}/g, " ").trim();
}

/** 自由文本 → 标题 / 小节 / 段落 / 数据说明 */
export function parseReport(text) {
  const lines = String(text ?? "").replace(/\r/g, "").split("\n");
  let title = "";
  const blocks = []; // {heading: string|null, paragraph: string}
  const disclosure = [];
  let pending = [];
  const flush = (heading) => {
    for (const p of pending) {
      if (/^数据说明[:：]/.test(p)) disclosure.push(p.replace(/^数据说明[:：]\s*/, ""));
      else blocks.push({ heading, paragraph: p });
    }
    pending = [];
  };
  for (const raw of lines) {
    const line = raw.trim();
    if (!line) {
      flush(blocks.length ? blocks[blocks.length - 1].heading : null);
      continue;
    }
    if (!title && line.startsWith("# ") && !line.startsWith("## ")) {
      title = sanitizeParagraphText(line.slice(2));
      continue;
    }
    if (line.startsWith("## ")) {
      flush(null);
      pending = [];
      blocks.push({ heading: sanitizeParagraphText(line.slice(3)), paragraph: null });
      continue;
    }
    const cleaned = sanitizeParagraphText(line);
    if (!cleaned) continue;
    if (blocks.length && blocks[blocks.length - 1].paragraph == null && blocks[blocks.length - 1].heading != null) {
      blocks[blocks.length - 1].paragraph = cleaned;
    } else {
      pending.push(cleaned);
    }
  }
  flush(blocks.length ? blocks[blocks.length - 1].heading : null);
  const sections = [];
  const loose = [];
  for (const b of blocks) {
    if (b.paragraph == null) continue;
    if (b.heading != null) {
      const last = sections[sections.length - 1];
      if (last && last.title === b.heading) last.paragraphs.push(b.paragraph);
      else sections.push({ title: b.heading || "小结", paragraphs: [b.paragraph] });
    } else {
      loose.push(b.paragraph);
    }
  }
  return { title, sections, loose, disclosure };
}

/** 段落 → 引用的事实编号（领域隔离 + 单位相容 + 数字命中；彻底杜绝跨领域裸数字碰瓷） */
function citedFactIds(paragraph, entries, reportDomains) {
  const paraStats = statsWithUnit(paragraph);
  if (!paraStats.length) return [];
  const paraDomains = inferTextDomains(paragraph);

  const scored = [];
  for (const e of entries) {
    const eDomains = inferEntryDomains(e);
    if (!isEntryAllowedForDomains(eDomains, reportDomains)) continue;

    const eStats = statsWithUnit(e.text);
    const fallbackValues = (e.values ?? []).map((v) => ({ value: v, family: null }));
    const candidates = eStats.length ? eStats : fallbackValues;

    let hitCount = 0;
    let unitBonus = 0;
    for (const ps of paraStats) {
      for (const cs of candidates) {
        if (ps.family && cs.family && ps.family !== cs.family) continue;
        if (statMatches({ value: ps.value }, [cs.value]) || statMatches({ value: cs.value }, [ps.value])) {
          hitCount += 1;
          if (ps.family && cs.family && ps.family === cs.family) unitBonus += 2;
          break;
        }
      }
    }
    if (hitCount > 0) {
      const domainBonus = paraDomains.size > 0 && hasIntersection(eDomains, paraDomains) ? 3 : 0;
      scored.push({ id: e.id, score: hitCount * 2 + unitBonus + domainBonus });
    }
  }

  scored.sort((a, b) => b.score - a.score);
  return scored.slice(0, 8).map((x) => x.id);
}

/**
 * 组装 CloudResult。
 * @returns {{result: object, empty: boolean}}
 */
/**
 * 组件就位（2026-11-20 报告改版）：anchorTitle（目标骨架关键词）按小节标题匹配，找不到放最后一节；
 * keywords（通用组件）找第一个提到关键词的小节，没人提到就不出（没被正文讨论的图是噪音）；
 * 每节最多 2 个关键词组件。anchor=-1 = 报告「总」区。
 */
export function anchorComponents(components, sections, textById) {
  const out = [];
  const perSection = new Map();
  const sectionText = sections.map((sec) => `${sec.title}${sec.paragraphClaimIDs.map((id) => textById.get(id) ?? "").join("")}`);
  for (const c of components ?? []) {
    let anchor = -1;
    if (c.anchorTitle) {
      let idx = sections.findIndex((sec) => sec.title.includes(c.anchorTitle));
      if (idx < 0 && c.anchorTitle === "还缺什么") idx = sections.findIndex((sec) => /缺/.test(sec.title));
      anchor = idx >= 0 ? idx : sections.length - 1;
    } else if (Array.isArray(c.keywords)) {
      const idx = sectionText.findIndex((text) => c.keywords.some((k) => k && text.includes(k)));
      if (idx < 0) continue;
      if ((perSection.get(idx) ?? 0) >= 2) continue;
      perSection.set(idx, (perSection.get(idx) ?? 0) + 1);
      anchor = idx;
    }
    out.push({ id: `c${out.length + 1}`, kind: c.kind, anchor, payload: c.payload });
  }
  return out;
}

export function mapReportToResult({ reportText, sheet, window, question = "", snapshotCoverage }) {
  const parsed = parseReport(reportText);
  const paragraphs = [...parsed.loose, ...parsed.sections.flatMap((s) => s.paragraphs)];
  const title = parsed.title || "深度分析";
  const narrativeSummary = paragraphs.length > 1 ? paragraphs[0] : (paragraphs[0] ?? "");
  const bodyParagraphs = paragraphs.length > 1 ? paragraphs.slice(1) : (paragraphs.length ? paragraphs : []);
  if (!bodyParagraphs.length) return { result: null, empty: true };

  const claims = bodyParagraphs.map((p, i) => {
    const hasVerifiedNumber = /\d/.test(p);
    return {
      id: `p${i + 1}`,
      type: "observation",
      displayText: p,
      // 证据引用刻意置空：iOS citedEvidence 会把「metricKey 命中」与「同数据集 rows」
      // 两条通道叠加，同一条事实会被列两次；改为把「被引用的事实」直接作为证据全集下发，
      // 引用过滤直通（无引用时原样保留），依据页一条不重复。
      evidenceIDs: [],
      metricAssertions: [],
      // 无可核验数值/证据锚点的纯文字段落不盲目赋 0.9 高置信度
      confidence: hasVerifiedNumber ? 0.9 : 0.6,
    };
  });
  const textById = new Map(claims.map((c) => [c.id, c.displayText]));

  let reportStructure = null;
  if (parsed.sections.length) {
    const cnNums = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十"];
    const idByParagraph = new Map(bodyParagraphs.map((p) => [p, null]));
    let idx = 0;
    for (const c of claims) idByParagraph.set(c.displayText, c.id);
    const sections = [];
    let usedIds = new Set();
    for (const s of parsed.sections) {
      const ids = s.paragraphs.map((p) => idByParagraph.get(p)).filter((id) => id && !usedIds.has(id));
      if (!ids.length) continue;
      ids.forEach((id) => usedIds.add(id));
      sections.push({ no: cnNums[sections.length] ?? "", title: s.title, kicker: null, paragraphClaimIDs: ids, chartHint: null, notice: null });
    }
    // 没归进小节的松散段落（导语之后的）放第一节之前，避免被 reportStructure 丢弃
    const looseIds = claims.filter((c) => !usedIds.has(c.id)).map((c) => c.id);
    if (looseIds.length) {
      sections.unshift({ no: "", title: "开篇", kicker: null, paragraphClaimIDs: looseIds, chartHint: null, notice: null });
    }
    // 「下一步」小节 → 结论条目（iOS 用编号条目渲染，分享图取第一条作「下一步」）
    const nextIdx = sections.findIndex((sec) => /^下一步/.test(sec.title));
    const conclusionItems = nextIdx >= 0
      ? sections.splice(nextIdx, 1)[0].paragraphClaimIDs.map((claimID) => ({ claimID, sub: "" }))
      : [];
    let numbered = 0;
    sections.forEach((sec) => { if (sec.title !== "开篇") sec.no = cnNums[numbered++] ?? ""; });
    if (sections.length || conclusionItems.length) {
      reportStructure = {
        sections,
        conclusionItems,
        disclosureNotes: parsed.disclosure,
      };
    }
  }

  // 证据全集 = 报告段落实际引用到的同领域事实（按相关性排序，上限 20；iOS 依据页最多展示 8 条）
  // 领域集合由「用户问题 + 报告标题 + 导语 + 正文」共同决定：单领域问题（如睡眠）绝不混入财务依据
  const reportDomains = inferTextDomains([question, title, narrativeSummary, ...bodyParagraphs].join("\n"));
  const allEntries = sheet.entries ?? [];
  const citedIds = new Set(bodyParagraphs.flatMap((p) => citedFactIds(p, allEntries, reportDomains)));
  const citedEntries = allEntries.filter((e) => citedIds.has(e.id)).slice(0, 20);
  const fallbackEntries = allEntries.filter((e) => isEntryAllowedForDomains(inferEntryDomains(e), reportDomains)).slice(0, 8);
  const evidenceEntries = citedEntries.length ? citedEntries : fallbackEntries;
  const evidence = evidenceEntries.map((e) => ({
    kind: "rows",
    metricKey: e.id,
    dataset: "facts",
    count: 1,
    excerpts: [e.text.length > 140 ? `${e.text.slice(0, 140)}…` : e.text],
  }));

  return {
    result: {
      title,
      narrativeSummary: narrativeSummary || null,
      keyInsight: null,
      reportStructure,
      reportComponents: anchorComponents(sheet.components ?? [], reportStructure?.sections ?? [], textById),
      claims,
      reasoning: "",
      evidence,
      warnings: [],
      goalScope: null,
      goalAdjustmentDraft: null,
      snapshotCoverage: snapshotCoverage ?? {},
      snapshotCutoffAt: sheet.window?.genMs ? new Date(sheet.window.genMs).toISOString() : null,
      taskRange: {
        label: window.label,
        start: Math.floor(window.startMs / 1000),
        end: Math.floor(window.endMs / 1000),
      },
      completedAt: new Date().toISOString(),
      engine: "deep-report-v1",
    },
    empty: false,
  };
}
