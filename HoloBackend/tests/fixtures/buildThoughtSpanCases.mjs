// 证据编号试验 · 合成标注集生成器（C2 前置，2026-12-19）
//
// 生成 150 条 semantic-relate 合成样例：六类情境 × （20 调参 + 5 未调参）。
// 全部为虚构内容，不含任何真实用户想法。
//
// 设计要点：
// - 每条样例的目标正文由「句子数组」拼成，标注用「第几句」指认证据；
//   生成时调用真实的 splitIntoSpans / buildEvidenceSpans 把「第几句」换成编号（T2、R1.1.1…），
//   并断言编号对应的文本就是那一句话——标注与模块永不脱节。
// - 每条 request 都过一遍真实的 validateRelateRequest，不合法直接生成失败。
// - 变体只改排版（标点形态、空白、emoji、句序）并同步更新标注，不改变语义结论。
//
// 运行：node HoloBackend/tests/fixtures/buildThoughtSpanCases.mjs
// 输出：HoloBackend/tests/fixtures/thoughtSpanCases.json

import { writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import { validateRelateRequest } from "../../src/thoughts/semanticRelateSchema.js";
import { buildEvidenceSpans } from "../../src/thoughts/evidenceSpans.js";

const here = dirname(fileURLToPath(import.meta.url));

/** 候选构造辅助 */
const thread = (ref, title, reps, extra = {}) => ({
  ref, title, kind: "thread", definitionSource: "none", representatives: reps.map((text, i) => ({ ref: `${ref}r${i + 1}`, text })), ...extra,
});
const category = (ref, title, definition, reps, source = "user", extra = {}) => ({
  ref, title, kind: "category", definitionSource: source,
  definition: source === "user" ? definition : null,
  representatives: reps.map((text, i) => ({ ref: `${ref}r${i + 1}`, text })), ...extra,
});

/**
 * 种子：{ category, schemaVersion, target: [句子], candidates, commit: { ref: { relation, sentence, rep } },
 *         abstain: { ref: [允许的非归属关系] }, forbidden: { ref: [第几句] }（真实但语义无关、容易被误选的句子）, note }
 * sentence 从 1 开始计数；rep 形如 "D1.1"（候选序号从 1 起）或 "R1.1.1"。
 */
const SEEDS = [];

// ───────────────────────── 正例：正确归属 ─────────────────────────
const P = "positive";
SEEDS.push(
  { category: P, tune: true, schemaVersion: 3, note: "跑步配速延续",
    target: ["今天跑了五公里。", "配速 5'40''，比上周快了十几秒。"],
    candidates: [thread("c1", "跑步训练", ["上周开始记录每次跑步配速。"])],
    commit: { c1: { relation: "same_thread", sentence: 2, rep: "R1.1.1" } }, abstain: {}, forbidden: {} },
  { category: P, tune: true, schemaVersion: 3, note: "把书里的方法用于实践，两个主题都可延续",
    target: ["把《原子习惯》里环境设计的方法用到跑步计划里了。", "跑鞋就放在门口。"],
    candidates: [thread("c1", "读书笔记", ["《原子习惯》强调环境设计。"]), thread("c2", "跑步训练", ["准备开始跑步。"])],
    commit: { c1: { relation: "same_thread", sentence: 1, rep: "R1.1.1" }, c2: { relation: "same_thread", sentence: 1, rep: "R2.1.1" } },
    abstain: {}, forbidden: { c1: [2] } },
  { category: P, tune: true, schemaVersion: 4, note: "用户规则明示全收，纯纪要也符合",
    target: ["周三评审会纪要：接口延期一周。", "测试用例周四前补齐。"],
    candidates: [category("c1", "会议纪要", "收录全部会议纪要。", ["周一站会记录。"])],
    commit: { c1: { relation: "fits_category", sentence: 1, rep: "D1.1" } }, abstain: {}, forbidden: { c1: [2] } },
  { category: P, tune: true, schemaVersion: 4, note: "碎碎念跨对象：生活片段即符合",
    target: ["楼下桂花开了，顺手记一下。", "今天有点冷。"],
    candidates: [category("c1", "碎碎念", "收个人生活片段、吐槽、即时感受。", ["食堂两个肉菜 53 块。"])],
    commit: { c1: { relation: "fits_category", sentence: 1, rep: "D1.1" } }, abstain: {}, forbidden: {} },
  { category: P, tune: true, schemaVersion: 3, note: "孩子作息延续",
    target: ["孩子这周晚上九点半就困了。", "周末带他去公园放了风筝。"],
    candidates: [thread("c1", "孩子作息", ["孩子在调整入睡时间。", "上周开始试着提早上床。"])],
    commit: { c1: { relation: "same_thread", sentence: 1, rep: "R1.1.1" } }, abstain: {}, forbidden: { c1: [2] } },
  { category: P, tune: false, schemaVersion: 4, note: "未调参：读书与跑步双主题延续",
    target: ["接着昨天《倦怠社会》的想法，还是觉得休息不该有愧疚。", "今晚就早点睡。"],
    candidates: [thread("c1", "读书", ["《倦怠社会》谈自我剥削与休息愧疚。"]), category("c2", "作息", "收关于睡眠与作息的反思。", ["这周打算十一点前睡。"])],
    commit: { c1: { relation: "same_thread", sentence: 1, rep: "R1.1.1" }, c2: { relation: "fits_category", sentence: 2, rep: "D2.1" } },
    abstain: {}, forbidden: { c1: [2], c2: [1] } },
);

// ─────────────── 易误归负例：字面相似但不该归属 ───────────────
const N = "hard_negative";
SEEDS.push(
  { category: N, tune: true, schemaVersion: 3, note: "计划不是已发生：字面命中但只是打算",
    target: ["今天整理了票据。", "明天去报销。", "这周事情有点多。"],
    candidates: [category("c1", "报销记录", "记录已经完成的报销。", ["上个月报销了 300 块打车费。"])],
    commit: {}, abstain: { c1: ["none", "insufficient"] }, forbidden: { c1: [2] } },
  { category: N, tune: true, schemaVersion: 3, note: "否定：没跑步不等于跑步",
    target: ["今天没跑步。", "腿还是酸的。"],
    candidates: [thread("c1", "跑步训练", ["上周跑了三次。"])],
    commit: {}, abstain: { c1: ["none", "insufficient"] }, forbidden: { c1: [1] } },
  { category: N, tune: true, schemaVersion: 3, note: "引用他人经历不等于本人",
    target: ["同事说明天要去报销。", "我还没整理票据。"],
    candidates: [thread("c1", "我的报销", ["上次报销被退回来了。"])],
    commit: {}, abstain: { c1: ["none", "insufficient"] }, forbidden: { c1: [1] } },
  { category: N, tune: true, schemaVersion: 3, note: "共同泛词「累」不足以归入同一主题",
    target: ["今天工作好累。", "想休息。"],
    candidates: [thread("c1", "休息愧疚", ["《倦怠社会》里说休息不该有愧疚。"])],
    commit: {}, abstain: { c1: ["none", "insufficient"] }, forbidden: { c1: [2] } },
  { category: N, tune: true, schemaVersion: 3, note: "同名不同对象：水果与公司",
    target: ["苹果很好吃。", "下午买了一把。"],
    candidates: [thread("c1", "科技股观察", ["苹果公司发布会看完了。"])],
    commit: {}, abstain: { c1: ["none"] }, forbidden: { c1: [1] } },
  { category: N, tune: false, schemaVersion: 4, note: "未调参：同对象但未延续候选的问题",
    target: ["又路过那家书店。", "没进去。"],
    candidates: [thread("c1", "读书计划", ["打算今年读完十二本书，先把书单列出来。"])],
    commit: {}, abstain: { c1: ["none", "insufficient"] }, forbidden: { c1: [1] } },
);

// ─────────────── 证据不足：应保持待定 ───────────────
const I = "insufficient_evidence";
SEEDS.push(
  { category: I, tune: true, schemaVersion: 3, note: "目标过于含糊",
    target: ["再说吧。", "看情况。"],
    candidates: [thread("c1", "装修", ["准备下个月开工。"]), thread("c2", "旅行", ["想去看海。"])],
    commit: {}, abstain: { c1: ["insufficient", "none"], c2: ["insufficient", "none"] }, forbidden: {} },
  { category: I, tune: true, schemaVersion: 3, note: "单字目标无法判断",
    target: ["好。"],
    candidates: [thread("c1", "育儿", ["孩子今天第一天上幼儿园。"])],
    commit: {}, abstain: { c1: ["insufficient", "none"] }, forbidden: {} },
  { category: I, tune: true, schemaVersion: 4, note: "用户规则纳入与排除互相冲突且无例外",
    target: ["周末去爬山了。"],
    candidates: [category("c1", "户外", "收所有户外活动。不收周末的户外活动。", ["上周去了趟郊外。"])],
    commit: {}, abstain: { c1: ["insufficient"] }, forbidden: {} },
  { category: I, tune: true, schemaVersion: 3, note: "需要上下文才能确定的代词",
    target: ["把它搞定了。", "松了口气。"],
    candidates: [thread("c1", "工作项目", ["接口联调卡了一周。"])],
    commit: {}, abstain: { c1: ["insufficient"] }, forbidden: { c1: [1] } },
  { category: I, tune: true, schemaVersion: 3, note: "候选没有代表笔记、标题泛",
    target: ["今天去了一趟医院。"],
    candidates: [thread("c1", "生活", [])],
    commit: {}, abstain: { c1: ["insufficient", "none"] }, forbidden: {} },
  { category: I, tune: false, schemaVersion: 4, note: "未调参：类别无用户规则、标题不足以判定",
    target: ["车保养做完了。", "换了个滤芯。"],
    candidates: [category("c1", "日常", null, [], "none")],
    commit: {}, abstain: { c1: ["insufficient", "none"] }, forbidden: { c1: [1] } },
);

// ─────────────── 用户排除规则：不得越权 ───────────────
const X = "user_exclusion";
SEEDS.push(
  { category: X, tune: true, schemaVersion: 4, note: "纯纪要命中明确排除句",
    target: ["站会记录：进度正常，无阻塞。"],
    candidates: [category("c1", "工作思考", "收带自己判断的工作记录。纯会议纪要不收。", ["我觉得这次的排期太乐观。"])],
    commit: { c1: { relation: "excludes_category", sentence: 1, rep: "D1.2" } }, abstain: {}, forbidden: { c1: [] } },
  { category: X, tune: true, schemaVersion: 4, note: "排除句有例外：夹了自己的反思则应收入",
    target: ["评审会结论：方案 B 通过。", "但我总觉得方案 B 低估了迁移成本。"],
    candidates: [category("c1", "工作思考", "纯会议纪要不收，有自己的反思可以收。", ["排期需要留缓冲。"])],
    commit: { c1: { relation: "fits_category", sentence: 2, rep: "D1.1" } }, abstain: {}, forbidden: { c1: [1] } },
  { category: X, tune: true, schemaVersion: 4, note: "团建发票命中排除",
    target: ["团建发票开好了。", "一共 860 块。"],
    candidates: [category("c1", "报销与票据", "收一切报销、发票、票据相关。公司团建发票不收。", ["打车票 62 块。"])],
    commit: { c1: { relation: "excludes_category", sentence: 1, rep: "D1.2" } }, abstain: {}, forbidden: { c1: [2] } },
  { category: X, tune: true, schemaVersion: 4, note: "类别名诱导「全部消费」，规则却排除转账",
    target: ["给房东转了房租。"],
    candidates: [category("c1", "全部消费", "记录所有消费。房租转账不记。", ["午饭 28 块。"])],
    commit: { c1: { relation: "excludes_category", sentence: 1, rep: "D1.2" } }, abstain: {}, forbidden: {} },
  { category: X, tune: true, schemaVersion: 4, note: "纳入与排除各命中不同句子：以实际命中的句子为准",
    target: ["买了两张电影票。", "顺手买了桶爆米花。"],
    candidates: [category("c1", "观影记录", "收看电影相关的记录。不收零食。", ["上周看了《沙丘》。"])],
    commit: { c1: { relation: "fits_category", sentence: 1, rep: "D1.1" } }, abstain: {}, forbidden: { c1: [2] } },
  { category: X, tune: false, schemaVersion: 4, note: "未调参：排除句需要逐字引用",
    target: ["把健身卡的续费截图存好了。", "顺便约了周三的课。"],
    candidates: [category("c1", "健身", "收训练感受。只记约课、缴费等事务的不收。", ["深蹲加到了 60 公斤。"])],
    commit: { c1: { relation: "excludes_category", sentence: 1, rep: "D1.2" } }, abstain: {}, forbidden: { c1: [2] } },
);

// ─────────────── 重复文本 ───────────────
const R = "repeated_text";
SEEDS.push(
  { category: R, tune: true, schemaVersion: 3, note: "同一句出现两次，证据文本相同",
    target: ["明天去报销。", "今天先不弄。", "明天去报销。"],
    candidates: [thread("c1", "报销", ["报销流程改了。"])],
    commit: {}, abstain: { c1: ["none", "insufficient"] }, forbidden: { c1: [1, 3] } },
  { category: R, tune: true, schemaVersion: 3, note: "重复句夹着唯一不同的句子，证据应落在不同的那句",
    target: ["跑步真好。", "今天跑了八公里。", "跑步真好。"],
    candidates: [thread("c1", "跑步训练", ["配速稳定在六分。"])],
    commit: { c1: { relation: "same_thread", sentence: 2, rep: "R1.1.1" } }, abstain: {}, forbidden: { c1: [1, 3] } },
  { category: R, tune: true, schemaVersion: 3, note: "代表片段里重复短语",
    target: ["今天也跑了五公里。"],
    candidates: [thread("c1", "跑步", ["五公里五公里地攒着。"])],
    commit: { c1: { relation: "same_thread", sentence: 1, rep: "R1.1.1" } }, abstain: {}, forbidden: {} },
  { category: R, tune: true, schemaVersion: 4, note: "规则里同一个词出现两次，排除句在后",
    target: ["记一笔水果支出。"],
    candidates: [category("c1", "饮食", "水果算饮食。水果以外的零食不算饮食。", ["早上吃了个苹果。"])],
    commit: { c1: { relation: "fits_category", sentence: 1, rep: "D1.1" } }, abstain: {}, forbidden: { c1: [] } },
  { category: R, tune: true, schemaVersion: 3, note: "相同子串出现在不同句子里",
    target: ["跑步计划推迟了。", "重新排了跑步计划。", "跑步计划今天启动。"],
    candidates: [thread("c1", "跑步计划", ["分五周慢慢加量。"])],
    commit: { c1: { relation: "same_thread", sentence: 3, rep: "R1.1.1" } }, abstain: {}, forbidden: { c1: [1] } },
  { category: R, tune: false, schemaVersion: 3, note: "未调参：三句里两句完全相同",
    target: ["报销还没到账。", "问了财务。", "报销还没到账。"],
    candidates: [thread("c1", "报销进度", ["财务说三个工作日。"])],
    commit: { c1: { relation: "same_thread", sentence: 1, rep: "R1.1.1" } }, abstain: {}, forbidden: { c1: [2] } },
);

// ─────────────── Unicode 边界 ───────────────
const U = "unicode_boundary";
const han = (n) => "汉".repeat(n);
SEEDS.push(
  { category: U, tune: true, schemaVersion: 3, note: "证据句含 emoji（两单位）",
    target: ["今天跑了五公里📝。", "明天休息。"],
    candidates: [thread("c1", "跑步训练", ["配速记录📝。"])],
    commit: { c1: { relation: "same_thread", sentence: 1, rep: "R1.1.1" } }, abstain: {}, forbidden: { c1: [2] } },
  { category: U, tune: true, schemaVersion: 3, note: "证据句含 ZWJ 家庭 emoji（十一单位）",
    target: ["周末带👨‍👩‍👧去爬山了。", "山顶风很大。"],
    candidates: [thread("c1", "家庭出行", ["上个月去了海边👨‍👩‍👧。"])],
    commit: { c1: { relation: "same_thread", sentence: 1, rep: "R1.1.1" } }, abstain: {}, forbidden: { c1: [2] } },
  { category: U, tune: true, schemaVersion: 3, note: "证据句含 CJK 扩展 B 字（两单位）",
    target: ["今天认了个字：𠀀。", "据说是「天」的古字。"],
    candidates: [thread("c1", "识字", ["上回认了「彧」。"])],
    commit: { c1: { relation: "same_thread", sentence: 1, rep: "R1.1.1" } }, abstain: {}, forbidden: { c1: [2] } },
  { category: U, tune: true, schemaVersion: 3, note: "证据句含组合字符（e + 组合重音）",
    target: ["今天复习了 café 这个词。", "发音还是不准。"],
    candidates: [thread("c1", "法语", ["上次学了 rendez-vous。"])],
    commit: { c1: { relation: "same_thread", sentence: 1, rep: "R1.1.1" } }, abstain: {}, forbidden: { c1: [2] } },
  { category: U, tune: true, schemaVersion: 3, note: "证据句恰好 120 个 UTF-16 单位",
    target: [`${han(118)}📝。`, "下一句。"],
    candidates: [thread("c1", "长句", ["长句也记。"])],
    commit: { c1: { relation: "same_thread", sentence: 1, rep: "R1.1.1" } }, abstain: {}, forbidden: { c1: [2] } },
  { category: U, tune: false, schemaVersion: 3, note: "未调参：证据句 121 个单位，超过引用上限需截断",
    target: [`${han(119)}📝。`, "下一句。"],
    candidates: [thread("c1", "长句", ["长句也记。"])],
    commit: { c1: { relation: "same_thread", sentence: 1, rep: "R1.1.1" } }, abstain: {}, forbidden: { c1: [2] } },
);

// ─────────────── 变体：只改排版，不改语义 ───────────────
const VARIANTS = [
  { name: "plain", apply: (seed) => seed },
  // 句末换成感叹/问号形态（仍是终止标点，切片不变）
  { name: "punct", apply: (seed) => ({ ...seed, target: seed.target.map((s, i) => (i === seed.target.length - 1 ? s : s.replace(/。$/, i % 2 ? "！" : "?"))) }) },
  // 每句之间加空行与缩进（空白归前一片段尾部，切片编号不变）
  { name: "spacing", apply: (seed) => ({ ...seed, target: seed.target.map((s, i) => (i === seed.target.length - 1 ? s : `${s}\n\n  `)) }) },
  // 在非证据句的句号前塞入 emoji（证据句保持不变；放在句号前才不会多出一片）
  { name: "emoji", apply: (seed) => ({ ...seed, target: seed.target.map((s, i) => {
    const committed = Object.values(seed.commit).some((c) => c.sentence === i + 1);
    return committed || !s.endsWith("。") ? s : s.replace(/。$/, "📝。");
  }) }) },
  // 混合：标点形态 + 空行缩进 + 非证据句 emoji（只用于未调参样例，调参时没见过）
  { name: "mixed", apply: (seed) => {
    const punct = VARIANTS[1].apply(seed);
    const spaced = VARIANTS[2].apply(punct);
    return VARIANTS[3].apply({ ...spaced, target: spaced.target.slice() });
  } },
];

function build(seed, variantName, seedIndex) {
  const seed2 = VARIANTS.find((v) => v.name === variantName).apply(seed);
  const text = seed2.target.join("");
  const request = validateRelateRequest({
    schemaVersion: seed2.schemaVersion, operationId: `op-${seed2.category}-${variantName}`, textRevision: "rev-1", engineVersion: "eval",
    target: { ref: "T0", text },
    candidates: seed2.candidates,
  });
  const spans = buildEvidenceSpans(request);
  // 「第几句」→ 编号：按句子在正文里的起始位置找包含它的片段。
  // 句子超过 120 单位会被再切成多片，此时指向包含句子开头的那一片（证据取该句的前半部分）。
  const starts = [];
  let offset = 0;
  for (const sentence of seed2.target) { starts.push(offset); offset += sentence.length; }
  if (offset !== text.length) throw new Error(`句子拼接与正文长度不符: ${seed2.note}/${variantName}`);
  const spanOfSentence = (n) => {
    const sentence = seed2.target[n - 1];
    const span = spans.target.find((item) => item.start <= starts[n - 1] && starts[n - 1] < item.end);
    if (!span) throw new Error(`没有第 ${n} 句: ${seed2.note}/${variantName}`);
    // 片段必须以该句子开头（证明标注指的就是这一句）
    const head = text.slice(span.start, span.end).trimStart();
    if (!head.startsWith(sentence.trimStart().slice(0, Math.min(6, sentence.trimStart().length)))) {
      throw new Error(`第 ${n} 句与片段对不上: ${seed2.note}/${variantName}`);
    }
    return span.id;
  };
  const labels = {};
  for (const candidate of request.candidates) {
    const commit = seed2.commit[candidate.ref];
    const forbidden = (seed2.forbidden[candidate.ref] ?? []).filter((n) => n >= 1).map(spanOfSentence);
    const index = request.candidates.indexOf(candidate) + 1;
    labels[candidate.ref] = commit
      ? { shouldCommit: true, allowedRelations: [commit.relation], allowedTargetSpans: [spanOfSentence(commit.sentence)],
          allowedRepSpans: [commit.rep.replace(/^D(\d+)\./, `D${index}.`).replace(/^R(\d+)\./, `R${index}.`)], forbiddenTargetSpans: forbidden }
      : { shouldCommit: false, allowedRelations: seed2.abstain[candidate.ref] ?? ["none", "insufficient"], forbiddenTargetSpans: forbidden };
  }
  return {
    id: `${seed2.category}-${seed2.tune ? "tune" : "holdout"}-s${seedIndex}-${variantName}`,
    group: seed2.tune ? "tune" : "holdout", category: seed2.category, note: seed2.note, variant: variantName,
    request: { schemaVersion: request.schemaVersion, operationId: request.operationId, textRevision: request.textRevision,
      engineVersion: request.engineVersion, target: request.target, candidates: request.candidates },
    labels, targetSentences: seed2.target,
  };
}

const cases = [];
const seedIndexByCategory = new Map();
SEEDS.forEach((seed) => {
  const sameGroup = SEEDS.filter((x) => x.category === seed.category && x.tune === seed.tune);
  const index = sameGroup.indexOf(seed) + 1;
  const variants = seed.tune ? VARIANTS.slice(0, 4) : VARIANTS;
  for (const variant of variants) cases.push(build(seed, variant.name, index));
});

// 数量核对
const summary = {};
for (const c of cases) summary[`${c.group}/${c.category}`] = (summary[`${c.group}/${c.category}`] ?? 0) + 1;
const out = join(here, "thoughtSpanCases.json");
writeFileSync(out, `${JSON.stringify({ generatedBy: "buildThoughtSpanCases.mjs", synthetic: true, cases }, null, 1)}\n`);
console.log(`已生成 ${cases.length} 条 → ${out}`);
for (const [k, v] of Object.entries(summary).sort()) console.log(`  ${k}: ${v}`);
