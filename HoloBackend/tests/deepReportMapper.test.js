import { test } from "node:test";
import assert from "node:assert/strict";
import { parseReport, sanitizeParagraphText, mapReportToResult } from "../src/agent/deepReport/mapper.js";

test("解析：标题/小节/段落/数据说明", () => {
  const parsed = parseReport("# 整体平稳，健身断了\n\n先说结论：这 30 天过得稳。\n\n## 钱去哪了\n\n房租是最大头。\n\n超市去了两次。\n\n数据说明：睡眠无数据，无法判断。");
  assert.equal(parsed.title, "整体平稳，健身断了");
  assert.deepEqual(parsed.sections.map((s) => s.title), ["钱去哪了"]);
  assert.deepEqual(parsed.sections[0].paragraphs, ["房租是最大头。", "超市去了两次。"]);
  assert.equal(parsed.loose.length, 1);
  assert.deepEqual(parsed.disclosure, ["睡眠无数据，无法判断。"]);
});

test("清洗：剥掉 iOS sanitizer 会整段干掉的记号", () => {
  assert.equal(sanitizeParagraphText("**加粗** 和 __底线__ 去掉"), "加粗 和 底线 去掉");
  assert.equal(sanitizeParagraphText("- 列表项变段落"), "列表项变段落");
  assert.equal(sanitizeParagraphText("引用 finance.transactions 数据集"), "引用 数据 数据集");
  assert.equal(sanitizeParagraphText("value = 6.2 小时"), "value 是 6.2 小时");
  assert.equal(sanitizeParagraphText("sum(amount) 聚合"), "sum（amount) 聚合"); // iOS 只拦「xx(」，右括号无碍
  assert.equal(sanitizeParagraphText("per_day 换成空格"), "per day 换成空格");
});

test("映射：导语/claims/小节引用/证据/taskRange 必填", () => {
  const sheet = {
    window: resolveWindow(),
    text: "",
    entries: [
      { id: "F001", text: "本期支出合计 15321.96 元，共 68 笔。", values: [15321.96] },
      { id: "F002", text: "健身本期完成 6 天。", values: [6] },
    ],
    whitelist: [15321.96, 6],
  };
  const { result, empty } = mapReportToResult({
    reportText: "# 收入涨了\n\n导语：整体稳住了。\n\n支出合计 15322 元。\n\n健身完成了 6 天。\n\n数据说明：睡眠无数据。",
    sheet,
    window: sheet.window,
    snapshotCoverage: { "finance.transactions": { totalRows: 10, providedRows: 10, truncated: false, coveredFrom: null } },
  });
  assert.equal(empty, false);
  assert.equal(result.title, "收入涨了");
  assert.equal(result.narrativeSummary, "导语：整体稳住了。");
  assert.equal(result.claims.length, 2);
  assert.equal(result.claims[0].displayText, "支出合计 15322 元。");
  assert.deepEqual(result.claims[0].evidenceIDs, [], "引用走证据全集，不做逐条引用（防 iOS 双通道重复）");
  assert.ok(result.evidence.some((e) => e.metricKey === "F001"), "被引用的事实进证据全集");
  assert.equal(result.taskRange.label, "最近30天");
  assert.equal(typeof result.taskRange.start, "number");
  assert.equal(result.engine, "deep-report-v1");
  assert.equal(result.warnings.length, 0);
  assert.ok(result.evidence.length >= 1);
  assert.equal(result.evidence[0].kind, "rows");
});

test("映射：全部段落为空时报 empty，调用方失败处理", () => {
  const sheet = { window: resolveWindow(), entries: [], whitelist: [] };
  const { result, empty } = mapReportToResult({ reportText: "# 只有标题", sheet, window: sheet.window });
  assert.equal(empty, true);
  assert.equal(result, null);
});

test("小节映射：无 ## 时 reportStructure 为空（App 回退旧版式），有 ## 时引用 claim", () => {
  const sheet = { window: resolveWindow(), entries: [], whitelist: [] };
  const noSections = mapReportToResult({ reportText: "# 标题\n\n第一段。\n\n第二段。", sheet, window: sheet.window });
  assert.equal(noSections.result.reportStructure, null);
  assert.equal(noSections.result.claims.length, 1, "首段为导语，其余为 claims");

  const withSections = mapReportToResult({ reportText: "# 标题\n\n导语段。\n\n## 钱包\n\n房租 5000 元。\n\n## 身体\n\n健身少了。\n\n数据说明：无。", sheet, window: sheet.window });
  const rs = withSections.result.reportStructure;
  assert.equal(withSections.result.narrativeSummary, "导语段。", "首个松散段作导语");
  assert.equal(rs.sections.length, 2, "导语不占小节；两个 ## 各成节");
  assert.equal(rs.sections.find((s) => s.title === "钱包").paragraphClaimIDs.length, 1);
  assert.deepEqual(rs.disclosureNotes, ["无。"]);
});

test("依据领域隔离：睡眠报告不会因数字碰瓷或兜底混入财务依据", () => {
  const sheet = {
    window: resolveWindow(),
    text: "",
    entries: [
      { id: "F001", section: "财务·总览（全部支出，含一次性项目）", text: "本期支出合计 6000 元，共 27 笔，其中外卖 7 笔、单笔最低 6 元。", values: [6000, 27, 7, 6] },
      { id: "F002", section: "财务·日常支出分类", text: "餐饮支出 910 元，共 7 笔。", values: [910, 7] },
      { id: "F003", section: "一起变化检查（按天对齐）", text: "入睡越晚的日子支出越高（r=0.42，共 27 天）。", values: [0.42, 27] },
      { id: "F004", section: "健康·睡眠（时长单位小时；结构字段缺失代表设备没记录，不是 0）", text: "本期有效睡眠 27 晚，有 7 晚睡不足 6 小时，最短 0.8 小时，最长 9.1 小时。", values: [27, 7, 6, 0.8, 9.1] },
    ],
    whitelist: [6000, 27, 7, 6, 910, 0.42, 0.8, 9.1],
  };

  const { result } = mapReportToResult({
    question: "最近一个月我的睡眠怎么样？",
    reportText: "# 最近一个月入睡依然偏晚\n\n这一个月睡眠总量起伏较大。\n\n但 27 个晚上，没有一晚是在零点前睡的。\n\n这一个月里有 7 晚睡不足 6 小时，最短 0.8 小时，最长 9.1 小时。",
    sheet,
    window: sheet.window,
  });

  const keys = result.evidence.map((e) => e.metricKey);
  assert.deepEqual(keys, ["F004"], "睡眠报告只应保留睡眠事实，绝不混入财务或含财务的跨领域事实");

  // 无数字命中时兜底也不能塞入财务事实
  const { result: noNum } = mapReportToResult({
    question: "最近睡眠规律吗？",
    reportText: "# 睡眠作息偏晚\n\n最近一个月整体作息偏晚。\n\n入睡时间依然集中在凌晨，建议先提早一刻钟。",
    sheet,
    window: sheet.window,
  });
  assert.deepEqual(noNum.evidence.map((e) => e.metricKey), ["F004"], "兜底也只取同领域事实，不无脑取排最前面的财务事实");
});

test("依据对抗边界：跨领域提问不误杀财务依据，纯习惯报告不混入相关消费并列", () => {
  const sheet = {
    window: resolveWindow(),
    text: "",
    entries: [
      { id: "F001", section: "财务·总览（全部支出，含一次性项目）", text: "本期支出合计 6000 元，共 27 笔。", values: [6000, 27] },
      { id: "F002", section: "习惯（「完成」= 当天有打卡；计数型给数量；测量型给测量值）", text: "戒烟与相关消费并列：本期记录累计 12 次；同期相关消费 7 笔，合计 210 元。", values: [12, 7, 210] },
      { id: "F003", section: "习惯（「完成」= 当天有打卡；计数型给数量；测量型给测量值）", text: "冥想本期完成 12 天，连续 7 天。", values: [12, 7] },
      { id: "F004", section: "健康·睡眠", text: "本期有效睡眠 27 晚，均长 6.5 小时。", values: [27, 6.5] },
    ],
    whitelist: [6000, 27, 12, 7, 210, 6.5],
  };

  // 1) 跨领域问题（睡眠 + 花销）应同时保留财务和健康依据
  const { result: cross } = mapReportToResult({
    question: "最近花销变大是不是跟熬夜有关？",
    reportText: "# 熬夜和花销同时走高\n\n这一个月支出和晚睡都在偏高区间。\n\n## 睡眠与支出\n\n本期支出合计 6000 元，同期 27 晚均长 6.5 小时。",
    sheet,
    window: sheet.window,
  });
  assert.deepEqual(cross.evidence.map((e) => e.metricKey), ["F001", "F004"], "跨领域问题合法保留财务与健康依据");

  // 2) 纯习惯问题不得把「习惯·相关消费并列（含金额）」混入依据
  const { result: habitOnly } = mapReportToResult({
    question: "我最近冥想习惯坚持得怎么样？",
    reportText: "# 冥想习惯正在企稳\n\n最近一个月冥想节奏比之前更稳。\n\n## 打卡表现\n\n冥想本期完成 12 天，最长连续 7 天。",
    sheet,
    window: sheet.window,
  });
  assert.deepEqual(habitOnly.evidence.map((e) => e.metricKey), ["F003"], "纯习惯报告不得混入带消费金额的并列条目");
});

function resolveWindow() {
  return {
    label: "最近30天",
    startMs: Date.parse("2026-10-08T00:00:00+08:00"),
    endMs: Date.parse("2026-11-07T12:00:00+08:00"),
    prevStartMs: Date.parse("2026-09-08T00:00:00+08:00"),
    hasPrev: true,
    genMs: Date.parse("2026-11-07T12:00:00+08:00"),
  };
}
