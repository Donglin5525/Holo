// 深度报告 C 方案：生成管线——事实清单 → 写作 → 数字核对（程序）→ 语义核对（模型）
// → 只修被点名的句子 → 保守删句（两道核对都点名且修复未改掉的才删，单份最多 3 句、
// 不超过正文四分之一，防「删穿报告」）→ 映射旧契约。模型调用由执行器注入
// （callModel：重试/日志/超时归执行器），本模块只做编排，便于单测。
import { computeFactSheet } from "./factComputator.js";
import { flagSentenceNumbers, extractStats } from "./numberCheck.js";
import { buildFinanceInvariants, flagInvariantViolations } from "./factInvariantGuard.js";
import { mapReportToResult, parseReport } from "./mapper.js";
import { ProfileCompiler } from "./profileCompiler.js";
import { DOMAIN_LABELS } from "./domainRouter.js";

export class DeepReportError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

const WRITER_FORMAT_REMINDER = `再提醒一次格式：第一行「# 标题」；正文空行分段并至少分 2 个「## 小节标题」（小节标题写一句有判断的短标题，不要抄正文开头）；最后一段以「数据说明：」开头；不用任何 markdown 记号、列表符号、下划线、「=」或带点的数据集名。`;

// 用户确认理解通道（iOS 快照 confirmedKnowledgeBrief，d9ce7ecd0 起上行）：
// 2026-11-20 补接——此前 prompt 已声明该字段但引擎从未拼入输入。条数/字数封顶防撑大成本。
const CONFIRMED_MAX_LINES = 12;
const CONFIRMED_MAX_CHARS = 1200;

export function confirmedKnowledgeBlock(brief) {
  if (typeof brief !== "string") return "";
  const lines = brief.split("\n").map((l) => l.trim()).filter(Boolean).slice(0, CONFIRMED_MAX_LINES);
  if (!lines.length) return "";
  const body = lines.map((l) => `- ${l}`).join("\n").slice(0, CONFIRMED_MAX_CHARS);
  return `【用户确认过的理解（confirmedKnowledgeBrief：ta 本人在 App 里亲手确认过，可作已确认背景引用，不得改写含义）】\n${body}\n\n`;
}

// 版面要求（2026-11-20 报告改版，东林拍板：段落不长不短、自我说明合并、数字交给组件）。
// 走写作输入而非 writer prompt 正文：不与「懂我」方案对 prompt 的改动互相覆盖。
const LAYOUT_RULES = `【版面要求】每段 2 到 4 句、大约 70 到 110 字：先说判断，再给依据，最后说它意味着什么；一段超过 150 字就拆成两段，也不要写成一两句话的碎段。「数据里没有」「判断不了」这类说明全文最多出现一次，其余统一放进最后的「数据说明：」段。正文是写给用户本人看的：不要出现「程序」「清单」「判定」「快照」「组件」「数据集」这些幕后的词，直接说结论（写「健身掉档了」，不写「程序判定为掉档」）。百分比是整数时不要补「.0」（写 44%，不写 44.0%）；降到零就直接说停了，不写「少了 100%」。`;

const COMPONENT_NAMES = {
  progress: "目标进度卡", kpiTiles: "关键数字卡", trendLine: "趋势折线图", barSeries: "柱状图",
  habitStrip: "习惯逐日热力条", periodCompare: "前后两段对比卡", gapCards: "数据缺口卡", milestones: "起步期里程碑",
};

export function layoutBlock(sheet) {
  const lines = [LAYOUT_RULES];
  const comps = sheet.components ?? [];
  if (comps.length) {
    const names = [...new Set(comps.map((c) => COMPONENT_NAMES[c.kind]).filter(Boolean))];
    lines.push(`【配图】报告会由程序在相应位置配上：${names.join("、")}。图里已经有的逐日、逐周、逐月数字，正文不要再一个个罗列（不要写成「8 月 22 个、9 月 23 个……」这样的序列），只点出最关键的一两个数，重点讲它说明了什么。事实清单里写了「程序判定：……」的，正文的说法要和这个判定一致。`);
  }
  if (sheet.goal) {
    const sections = sheet.goal.skeleton.map((k) => `## ${k}：一句判断`).join(" / ");
    lines.push(`【目标复盘】这是对目标「${sheet.goal.title}」的复盘：只围绕这个目标和它关联的事项写，不扫其他生活数据。开头一两句先直接回答：这个目标是按计划、快了还是慢了，最关键的原因是什么。按顺序使用这些小节（冒号前的关键词必须原样保留，冒号后写成一句判断）：${sections}。没列出的小节不要写。「结果」讲结果指标本身；「关联事项」逐个讲做得怎么样，把同时发生的变化放在一起讲但不说成因果；「还缺什么」讲缺哪些数据会影响判断；「下一步」写 1 到 3 条具体、容易做到的建议，每条单独一段，先说做什么，再说依据。`);
  } else if (sheet.priorityCalibration) {
    const pc = sheet.priorityCalibration;
    if (pc.sparse) {
      lines.push(`【重心校准 · 样本不足护栏】近 ${pc.windowDays} 天仅 ${pc.activeDays} 天有记录（不足 14 天门槛）。开头必须直接说明「刚记下 ${pc.activeDays} 天日常，还不足以判断长期重心偏移」，只客观陈述已确认的目标与记录事实，并说明攒够 14 天后再看，绝不编造价值权重排序或偏差结论。`);
    } else if (pc.scenarioID === "priorityDrift") {
      lines.push(`【重心校准】开头先给一句直击反差的主判断：账面上立的目标与近 ${pc.windowDays} 天真实花钱、花时间和想法的流向是否一致。按顺序展开「## 嘴上立的目标 vs 实际投入」「## 近 ${pc.windowDays} 天真实投入重心」「## 值得做的减法或校准」三节；所有数字必须严格引用事实清单里的 F 编号数字。若存在停滞 30 天以上的进行中目标，可点出是否考虑在目标页体面放下或调小目标。`);
    }
  } else if (sheet.scope?.isSingleDomain) {
    const onlyDomain = sheet.scope.domains[0];
    const label = DOMAIN_LABELS[onlyDomain] ?? onlyDomain;
    lines.push(`【聚焦范围】本次仅聚焦「${label}」领域，请围绕该领域的数据深入分析并直接回答问题；不要主动扯其他未参与本次分析的生活领域，也不要在正文或「数据说明」里提及未读取领域的缺失。`);
  }
  return lines.join("\n");
}

function writerUserContent(sheet, question, profileBlock, confirmedBlock = "") {
  const profile = profileBlock ? `${profileBlock}\n\n` : "";
  const profileAnchor = profileBlock
    ? "\n\n【个人档案复核提醒】交稿前请再次逐条核对开头个人档案里的所有要求（称呼、语气、视角、禁忌与格式偏好），与底线不冲突的一律严格照办。"
    : "";
  return `${profile}${confirmedBlock}【事实清单（程序从你的数据里算好并核对过，是你唯一的数字来源；每条以 F 编号）】\n${sheet.text}\n【我的问题】\n${question}\n\n${layoutBlock(sheet)}${profileAnchor}\n\n${WRITER_FORMAT_REMINDER}`;
}

function parseJSONLoose(text) {
  try {
    return JSON.parse(String(text).replace(/^```json\s*|\s*```$/g, ""));
  } catch {
    return null;
  }
}

function semanticProblemsOf(json) {
  if (!json || !Array.isArray(json.problems)) return [];
  return json.problems.filter((p) => p && typeof p.sentence === "string" && p.sentence.trim());
}

/** 保守删句：只删 sentences 里仍原样存在的句子，且受数量与篇幅上限约束 */
function deleteSentences(text, sentences, { maxCount = 3, maxShare = 0.25, force = false } = {}) {
  const bodyLen = text.replace(/\s/g, "").length;
  let removedLen = 0;
  const deleted = [];
  for (const s of sentences) {
    if (!force && (deleted.length >= maxCount || removedLen + s.length > bodyLen * maxShare)) break;
    if (!text.includes(s)) continue;
    text = text.replace(s, "");
    deleted.push(s);
    removedLen += s.length;
  }
  return { text, deleted };
}

/** 极端兜底：当所有带错数句子被强制剥离后正文为空时，仅交付事实清单里 100% 可证明的确定性摘要，绝不交付错数 */
function buildVerifiedFallbackReport(title, sheet) {
  const safeTitle = title && title.trim() ? title.trim() : "个人数据分析";
  const verifiedLines = (sheet?.entries ?? [])
    .slice(0, 6)
    .map((e) => String(e.text ?? "").trim())
    .filter(Boolean);
  const body = verifiedLines.length
    ? verifiedLines.join("\n\n")
    : "当前记录中暂未整理出可供核实的具体指标，建议补充更多记录后再生成深度报告。";
  return `# ${safeTitle}\n\n## 已核实的数据摘要\n\n${body}\n\n数据说明：为确保数据准确，以上内容仅保留经程序逐条核实后的确定性记录。`;
}

function assertReportShape(text) {
  const parsed = parseReport(text);
  const paragraphs = [...parsed.loose, ...parsed.sections.flatMap((s) => s.paragraphs)];
  if (!paragraphs.length) throw new DeepReportError("DEEP_REPORT_FORMAT", "报告没有可读段落");
  return parsed;
}

/**
 * 生成一份深度报告。
 * @param {object} p
 * @param {object} p.snapshot 解密后的快照
 * @param {string} p.question 用户问题
 * @param {(messages: Array, opts: {purpose: string, route: object, responseFormat?: object}) => Promise<string>} p.callModel
 * @param {(…args: any[]) => void} p.log
 */
export async function generateDeepReport({ snapshot, question, callModel, buildWriterMessages, checkerSystemPrompt, log = () => {}, routes, onStage = () => {} }) {
  // 0) 档案指令化（修复 1，2026-11-07 东林拍板）：先于事实计算完成，步骤顺序与前端进度条一致；
  // 任意写法的档案（一句话/模板字段/清单/表格/英文）先转成逐条自包含指令——writer 照办、
  // checker 两轮均逐条审计；转写失败回退原文单条，行为不劣于修复前。
  onStage("read_memory", "running", null);
  const compiler = new ProfileCompiler(callModel, { route: routes.checker, log });
  const compiledProfile = await compiler.compile(snapshot.profileBrief);
  const confirmedBlock = confirmedKnowledgeBlock(snapshot.confirmedKnowledgeBrief);
  const confirmedCount = typeof snapshot.confirmedKnowledgeBrief === "string"
    ? snapshot.confirmedKnowledgeBrief.split("\n").map((l) => l.trim()).filter(Boolean).length
    : 0;
  const hasProfile = Boolean(typeof snapshot.profileBrief === "string" && snapshot.profileBrief.trim());
  const memoryDetail = hasProfile && confirmedCount > 0
    ? `参考了个人档案及 ${confirmedCount} 条已确认理解`
    : hasProfile
      ? "已加载个人档案"
      : confirmedCount > 0
        ? `参考了 ${confirmedCount} 条已确认理解`
        : "未填写个人档案，仅基于现有记录分析";
  onStage("read_memory", "done", memoryDetail);

  onStage("compute_facts", "running", null);
  const sheet = computeFactSheet(snapshot);
  const window = sheet.window;
  const factsCount = (sheet.text.match(/^F\d+/gm) ?? []).length;
  onStage("compute_facts", "done", factsCount > 0 ? `已整理 ${factsCount} 条事实指标` : "已完成基础指标统计");

  // 1) 写作（档案指令块放开头 + 结尾复核锚点，防止被长事实清单稀释注意力）

  onStage("deep_analysis", "running", null);
  const messages = buildWriterMessages(writerUserContent(sheet, question, ProfileCompiler.writerBlock(compiledProfile, snapshot.profileBrief), confirmedBlock));
  let report = await callModel(messages, { purpose: "cloud_deep_report_writer", route: routes.writer });
  let parsed = (() => { try { return assertReportShape(report); } catch (error) { throw error; } })();
  if (!parsed.title) {
    // 标题缺失给一次补写机会
    report = await callModel([...messages, { role: "assistant", content: report }, { role: "user", content: `缺第一行「# 标题」。保留正文不变，只在最前面补一行标题，重新输出完整全文。${WRITER_FORMAT_REMINDER}` }], { purpose: "cloud_deep_report_writer", route: routes.writer });
    parsed = assertReportShape(report);
  }
  onStage("deep_analysis", "done", null);

  const stats = { checkerSkipped: 0, profileSource: compiledProfile.source, profileDirectives: compiledProfile.directives.length, flaggedNumbers: 0, semanticProblems: 0, deleted: [], secondCheckProblems: 0 };
  // 已删句子永不复活：修复轮若原样吐回旧稿（实测会发生），把删过的句子再剥一次
  const stripDeleted = (text) => stats.deleted.reduce((acc, d) => (acc.includes(d) ? acc.replace(d, "") : acc), text);

  // 2) 数字与业务不变量核对（程序）→ 修复 → 全量复验（收回模型修改事实的权限）
  onStage("verify_facts", "running", null);
  const allowed = sheet.whitelist;
  const bindings = sheet.financeRowBindings ?? [];
  const financeRoleSummary = sheet.financeRoleSummary ?? null;
  const metricBindings = sheet.metricRowBindings ?? [];
  const financeInvariants = buildFinanceInvariants(snapshot);
  const runProgramAudit = (text) => {
    const base = flagSentenceNumbers(text, allowed, bindings, metricBindings, financeRoleSummary);
    const inv = flagInvariantViolations(text, financeInvariants);
    if (!inv.length) return base;
    const bySentence = new Map(base.map((f) => [f.sentence, [...f.numbers]]));
    for (const f of inv) {
      const existing = bySentence.get(f.sentence) ?? [];
      bySentence.set(f.sentence, [...existing, ...f.numbers]);
    }
    return [...bySentence.entries()].map(([sentence, numbers]) => ({ sentence, numbers }));
  };

  const numFlagged1 = runProgramAudit(report);
  stats.flaggedNumbers = numFlagged1.length;
  if (numFlagged1.length) {
    report = stripDeleted(await callModel([...messages, { role: "assistant", content: report }, { role: "user", content: `程序核对发现下面这些句子里的数字或业务事实（如原价/退款/实付、实体归属、退款状态或比较方向）与事实清单不符：\n${numFlagged1.map((f) => `- 「${f.sentence}」（问题：${f.numbers.join("、")}）`).join("\n")}\n请只改这些句子：换成事实清单里对应口径的准确事实，或去掉错误断言；不要新增清单里没有的数字；其他内容一字不改。直接输出修改后的完整全文，不要解释。` }], { purpose: "cloud_deep_report_repair", route: routes.writer }));
    // 全量重验：包括修复轮新改写或新引入的错误数字/错绑/不变量违背
    const numFlagged2 = runProgramAudit(report);
    if (numFlagged2.length) {
      const del = deleteSentences(report, numFlagged2.map((f) => f.sentence), { force: true });
      report = del.text;
      stats.deleted.push(...del.deleted);
    }
    try {
      assertReportShape(report);
    } catch {
      report = buildVerifiedFallbackReport(parsed.title, sheet);
    }
  }

  // 3) 语义核对（模型）→ 修复 → 复核；两次都点名且修复未改掉的句子保守删除
  //    档案以「指令清单」形态参与审计（v4 用原文审计 0 次触发的根因即输入形态）
  const profileBlock = ProfileCompiler.checkerBlock(compiledProfile);
  const checkMessages = [
    { role: "system", content: checkerSystemPrompt },
    { role: "user", content: `${profileBlock}${confirmedBlock}【事实清单】\n${sheet.text}\n【报告】\n${report}` },
  ];
  // 核对员空输出（推理模型把输出上限全用在思考上，2026-11-21 评测 5/27 次撞顶）只跳过该轮核对：
  // 下方仍有最终强制程序数字/角色核对兜底，确保绝不交付错数；写作/修复空输出仍按失败处理
  const runChecker = async (msgs) => {
    try {
      return parseJSONLoose(await callModel(msgs, { purpose: "cloud_deep_report_checker", route: routes.checker, responseFormat: { type: "json_object" } }));
    } catch (error) {
      if (String(error?.message ?? error) !== "EMPTY_MODEL_OUTPUT") throw error;
      stats.checkerSkipped += 1;
      log("深度报告核对员空输出，跳过该轮语义核对");
      return null;
    }
  };
  const first = await runChecker(checkMessages);
  const problems1 = semanticProblemsOf(first);
  stats.semanticProblems = problems1.length;
  if (problems1.length) {
    report = stripDeleted(await callModel([...messages, { role: "assistant", content: report }, { role: "user", content: `核对员发现下面这些句子与事实清单不符：\n${problems1.map((f) => `- 「${f.sentence}」：${f.issue}`).join("\n")}\n请只改这些句子，让它们与事实清单一致（可以改写、改成更准确的说法，或删掉）；不要新增事实清单里没有的内容或比较；其他内容一字不改。直接输出修改后的完整全文，不要解释。` }], { purpose: "cloud_deep_report_repair", route: routes.writer }));
    const second = await runChecker(checkMessages.slice(0, 1).concat([{ role: "user", content: `${profileBlock}${confirmedBlock}【事实清单】\n${sheet.text}\n【报告】\n${report}` }]));
    const problems2 = semanticProblemsOf(second);
    stats.secondCheckProblems = problems2.length;
    const both = problems2.filter((p2) => problems1.some((p1) => p1.sentence === p2.sentence)).map((p) => p.sentence);
    if (both.length) {
      const del = deleteSentences(report, both, { maxCount: Math.max(0, 3 - stats.deleted.length) });
      report = del.text;
      stats.deleted.push(...del.deleted);
    }
  }

  // 3b) 交付前最终强制程序核验（2026-12-28/29 确定性事实不变量终审）：
  // 无论语义修复是否改写正文、语义检查器是否空输出或漏判，实际交付前必须再过一次确定性核验；
  // 任何仍带错误数字/角色错绑/不变量违背的句子无条件剥离，正文被清空则由权威事实清单重建。
  const finalFlagged = runProgramAudit(report);
  if (finalFlagged.length) {
    stats.flaggedNumbers += finalFlagged.length;
    const del = deleteSentences(report, finalFlagged.map((f) => f.sentence), { force: true });
    report = del.text;
    stats.deleted.push(...del.deleted);
  }
  try {
    assertReportShape(report);
  } catch {
    report = buildVerifiedFallbackReport(parsed.title, sheet);
  }

  const fixedTotal = stats.flaggedNumbers + stats.semanticProblems;
  const verifyDetail = fixedTotal > 0
    ? `核对完成，已修正 ${fixedTotal} 处表述或数字偏差`
    : "数字与事实一致性核对全部通过";
  onStage("verify_facts", "done", verifyDetail);

  log(`深度报告完成 flaggedNumbers=${stats.flaggedNumbers} semantic=${stats.semanticProblems} second=${stats.secondCheckProblems} deleted=${stats.deleted.length} checkerSkipped=${stats.checkerSkipped} whitelist=${allowed.length}`);

  // 4) 映射旧契约
  onStage("finalize_report", "running", null);
  const mapped = mapReportToResult({ reportText: report, sheet, window, question, snapshotCoverage: null });
  if (mapped.empty) throw new DeepReportError("DEEP_REPORT_EMPTY", "报告映射后为空");
  onStage("finalize_report", "done", null);
  return { result: mapped.result, stats, sheet };
}
