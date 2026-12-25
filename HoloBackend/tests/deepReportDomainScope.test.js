import test from "node:test";
import assert from "node:assert/strict";

import {
  ALL_ANALYSIS_DOMAINS,
  classifyDomainScope,
  fallbackDomainScope,
  normalizeDomainScope,
} from "../src/agent/deepReport/domainRouter.js";
import { computeFactSheet } from "../src/agent/deepReport/factComputator.js";
import { generateDeepReport } from "../src/agent/deepReport/engine.js";
import { ProfileCompiler } from "../src/agent/deepReport/profileCompiler.js";

function makeFullSnapshot({ requestedDomains = null, includeCrossDomain = undefined, profileBrief = null } = {}) {
  const now = Date.parse("2026-12-18T10:00:00+08:00");
  const start = Math.floor((now - 30 * 86400_000) / 1000);
  const end = Math.floor(now / 1000);
  return {
    version: 1,
    generatedAt: "2026-12-18T10:00:00+08:00",
    historyDays: 180,
    profileBrief,
    answerTask: {
      scenarioID: "finance",
      userQuestion: "最近钱主要花在哪里？是大额还是小额？",
      questionKind: "diagnosis",
      primaryTimeRange: { label: "最近30天", start, end },
      answerChecklist: ["钱主要花在哪里"],
      ...(requestedDomains ? { requestedDomains } : {}),
      ...(includeCrossDomain !== undefined ? { includeCrossDomain } : {}),
    },
    datasets: {
      "finance.transactions": {
        rows: [
          { id: "f1", occurredAt: "2026-12-15T12:30:00+08:00", type: "expense", amount: 180, category: "餐饮", text: "朋友聚餐" },
          { id: "f2", occurredAt: "2026-12-10T18:20:00+08:00", type: "expense", amount: 520, category: "购物", text: "买冬装" },
          { id: "f3", occurredAt: "2026-12-05T09:00:00+08:00", type: "expense", amount: 68, category: "交通", text: "打车" },
          { id: "f4", occurredAt: "2026-11-28T13:00:00+08:00", type: "expense", amount: 120, category: "餐饮", text: "午饭" },
          { id: "f5", occurredAt: "2026-11-10T19:00:00+08:00", type: "expense", amount: 300, category: "购物", text: "日用品" },
          { id: "f6", occurredAt: "2026-10-15T12:00:00+08:00", type: "expense", amount: 450, category: "餐饮", text: "火锅" },
        ],
      },
      "habit.daily": {
        rows: [
          { id: "h1", occurredAt: "2026-12-16T08:00:00+08:00", habit: "早起阅读", value: 1, type: "check", polarity: "positive" },
          { id: "h2", occurredAt: "2026-12-14T08:00:00+08:00", habit: "早起阅读", value: 1, type: "check", polarity: "positive" },
        ],
      },
      "task.daily": {
        rows: [
          { id: "t1", occurredAt: "2026-12-15T10:00:00+08:00", value: 3, highPriorityValue: 1 },
        ],
      },
      "thought.daily": {
        rows: [
          { id: "th1", occurredAt: "2026-12-15T21:00:00+08:00", value: 2 },
        ],
      },
      "anniversary.events": {
        rows: [
          { id: "a1", occurredAt: "2026-12-25T00:00:00+08:00", title: "圣诞节", daysUntil: 7 },
        ],
      },
    },
  };
}

test("domainRouter: 兜底策略覆盖纯单域、定向跨域、泛问默认全域与追问继承", () => {
  const singleFinance = fallbackDomainScope({ question: "最近的钱主要花在了哪里？是大额还是小额？" });
  assert.equal(singleFinance.mode, "single");
  assert.deepEqual(singleFinance.domains, ["finance"]);
  assert.equal(singleFinance.includeCrossDomain, false);

  const singleHealth = fallbackDomainScope({ question: "最近我的睡眠时长和作息节奏有变化吗？" });
  assert.equal(singleHealth.mode, "single");
  assert.deepEqual(singleHealth.domains, ["health"]);
  assert.equal(singleHealth.includeCrossDomain, false);

  const singleHabit = fallbackDomainScope({ question: "最近哪项习惯打卡中断了？" });
  assert.equal(singleHabit.mode, "single");
  assert.deepEqual(singleHabit.domains, ["habit"]);

  const multiCross = fallbackDomainScope({ question: "最近花钱变多是不是因为睡眠不好太累了？" });
  assert.equal(multiCross.mode, "multi");
  assert.ok(multiCross.domains.includes("finance"));
  assert.ok(multiCross.domains.includes("health"));
  assert.equal(multiCross.includeCrossDomain, true);

  const broadAll = fallbackDomainScope({ question: "帮我复盘一下这个月整体过得怎么样" });
  assert.equal(broadAll.mode, "all");
  assert.deepEqual(broadAll.domains, [...ALL_ANALYSIS_DOMAINS]);
  assert.equal(broadAll.includeCrossDomain, true);

  const vagueAll = fallbackDomainScope({ question: "最近总觉得哪里不太对劲" });
  assert.equal(vagueAll.mode, "all");
  assert.deepEqual(vagueAll.domains, [...ALL_ANALYSIS_DOMAINS]);

  const followUpFinance = fallbackDomainScope({
    question: "那这几个大头怎么省？",
    parentReportBrief: "上期消费总支出 3200 元，主要集中在餐饮和购物。",
  });
  assert.equal(followUpFinance.mode, "single");
  assert.deepEqual(followUpFinance.domains, ["finance"]);
});

test("domainRouter: LLM 定域优先按原话生效，超时或非法 JSON 自动平滑兜底", async () => {
  const llmResult = await classifyDomainScope({
    question: "最近乱花钱是不是跟最近加班太多有关？",
    scenarioId: "finance",
    callModel: async () => JSON.stringify({
      mode: "multi",
      domains: ["finance", "task"],
      includeCrossDomain: true,
      reason: "探究消费与加班任务的关系",
    }),
  });
  assert.equal(llmResult.source, "llm");
  assert.equal(llmResult.mode, "multi");
  assert.deepEqual(llmResult.domains, ["finance", "task"]);
  assert.equal(llmResult.includeCrossDomain, true);

  // 超时兜底不抛错
  const timedOut = await classifyDomainScope({
    question: "最近钱花哪了？",
    timeoutMs: 30,
    callModel: () => new Promise((resolve) => setTimeout(() => resolve("{}"), 200)),
  });
  assert.equal(timedOut.source, "fallback");
  assert.equal(timedOut.mode, "single");
  assert.deepEqual(timedOut.domains, ["finance"]);

  // 非法 JSON 兜底
  const invalidJson = await classifyDomainScope({
    question: "帮我看看最近整体状态",
    callModel: async () => "not json at all",
  });
  assert.equal(invalidJson.source, "fallback");
  assert.equal(invalidJson.mode, "all");

  // 归一化校验
  assert.equal(normalizeDomainScope({ mode: "single", domains: ["unknown"] }), null);
});

test("factComputator: 单域财务彻底静音非财务事实与非财务图表，并生成财务图表", () => {
  const sheet = computeFactSheet(makeFullSnapshot({ requestedDomains: ["finance"], includeCrossDomain: false }));

  assert.equal(sheet.scope.isSingleDomain, true);
  assert.deepEqual(sheet.scope.domains, ["finance"]);

  // 财务事实在场
  assert.match(sheet.text, /【财务·总览/);
  assert.match(sheet.text, /【财务·支出分类/);

  // 非财务事实彻底静音
  assert.doesNotMatch(sheet.text, /早起阅读/);
  assert.doesNotMatch(sheet.text, /【任务】/);
  assert.doesNotMatch(sheet.text, /【想法记录】/);
  assert.doesNotMatch(sheet.text, /睡眠、步数等健康数据/);
  assert.doesNotMatch(sheet.text, /目标进度：快照里没有/);
  assert.doesNotMatch(sheet.text, /一起变化/);
  assert.doesNotMatch(sheet.text, /纪念日：圣诞节/);

  // 财务图表生成（前后对比卡 + 支出分类柱状图 + 按月支出趋势折线图），且不含习惯热力条
  const kinds = sheet.components.map((c) => c.kind);
  assert.ok(kinds.includes("periodCompare"), `应生成前后对比卡，实际: ${kinds}`);
  assert.ok(kinds.includes("barSeries"), `应生成分类柱状图，实际: ${kinds}`);
  assert.ok(kinds.includes("trendLine"), `应生成按月支出趋势图，实际: ${kinds}`);
  assert.ok(!kinds.includes("habitStrip"), "单域财务不应生成习惯热力条");
});

test("factComputator: 无上期记录时财务生成关键数字卡（kpiTiles）", () => {
  const snap = makeFullSnapshot({ requestedDomains: ["finance"], includeCrossDomain: false });
  snap.datasets["finance.transactions"].rows = snap.datasets["finance.transactions"].rows.slice(0, 3);
  const sheet = computeFactSheet(snap);
  const kinds = sheet.components.map((c) => c.kind);
  assert.ok(kinds.includes("kpiTiles"), `无上期记录时应生成 kpiTiles，实际: ${kinds}`);
});

test("engine: 个人档案在写作、第一轮语义核对、第二轮语义核对全链路携带，且单域注入聚焦约束", async () => {
  const snapshot = makeFullSnapshot({
    requestedDomains: ["finance"],
    includeCrossDomain: false,
    profileBrief: "请称呼我为东林，语气直接简洁。",
  });

  const capturedCalls = [];
  let checkerRound = 0;

  const { result } = await generateDeepReport({
    snapshot,
    question: "最近钱主要花在哪里？",
    routes: { writer: { model: "mock" }, checker: { model: "mock" } },
    buildWriterMessages: (userContent) => [{ role: "user", content: userContent }],
    checkerSystemPrompt: "你是核对员",
    callModel: async (messages, opts) => {
      capturedCalls.push({ purpose: opts.purpose, messages });
      if (opts.purpose === "cloud_deep_report_profile") {
        return JSON.stringify({ directives: ["称呼用户为东林", "语气直接简洁"] });
      }
      if (opts.purpose === "cloud_deep_report_writer") {
        return "# 东林，近30天钱主要花在购物和餐饮\n\n## 支出集中在购物和餐饮\n\n东林，本期总支出 768 元，共 3 笔，其中购物 520 元是大头。\n\n## 与上期相比略有增加\n\n本期比上期有所上升，主要由冬季置装带动。\n\n数据说明：以上仅基于近 30 天消费记录统计。";
      }
      if (opts.purpose === "cloud_deep_report_checker") {
        checkerRound += 1;
        if (checkerRound === 1) {
          return JSON.stringify({
            problems: [{ sentence: "本期比上期有所上升，主要由冬季置装带动。", issue: "测试触发二轮复核" }],
          });
        }
        return JSON.stringify({ problems: [] });
      }
      if (opts.purpose === "cloud_deep_report_repair") {
        return "# 东林，近30天钱主要花在购物和餐饮\n\n## 支出集中在购物和餐饮\n\n东林，本期总支出 768 元，共 3 笔，其中购物 520 元是大头。\n\n## 与上期相比略有变化\n\n本期支出与上期相比有波动，购物支出占比最高。\n\n数据说明：以上仅基于近 30 天消费记录统计。";
      }
      throw new Error(`unexpected purpose: ${opts.purpose}`);
    },
  });

  assert.ok(result.title.includes("东林"));

  const writerCall = capturedCalls.find((c) => c.purpose === "cloud_deep_report_writer");
  const writerPrompt = writerCall.messages[0].content;
  assert.match(writerPrompt, /称呼用户为东林/);
  assert.match(writerPrompt, /个人档案复核提醒/);
  assert.match(writerPrompt, /本次仅聚焦「消费与收支」领域/);

  const checkerCalls = capturedCalls.filter((c) => c.purpose === "cloud_deep_report_checker");
  assert.equal(checkerCalls.length, 2, "应触发两轮语义核对");
  assert.match(checkerCalls[0].messages[1].content, /称呼用户为东林/, "第一轮核对必须含个人档案指令");
  assert.match(checkerCalls[1].messages[1].content, /称呼用户为东林/, "第二轮复核必须含个人档案指令");

  // 空档案不输出空壳指令块
  assert.equal(ProfileCompiler.writerBlock({ directives: [], source: "empty" }, ""), "");
});
