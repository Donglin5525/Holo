import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { flagSentenceNumbers, flagDateMetricMisbindings, flagFinanceRoleMisbindings } from "../src/agent/deepReport/numberCheck.js";
import { computeFactSheet, resolveTzOffsetMs } from "../src/agent/deepReport/factComputator.js";
import { generateDeepReport } from "../src/agent/deepReport/engine.js";
import { checkInsightOutput, extractAllowedNumbersFromMaterial } from "../src/agent/insightOutputValidator.js";
import { validatedInsight } from "../src/agent/insightDelivery.js";

describe("HoloAI 非财务个人数据可信度后端防线", () => {
  it("flagDateMetricMisbindings 拦截非财务「日期—睡眠/习惯」错绑，放行正确绑定", () => {
    const metricBindings = [
      { month: 12, day: 5, kind: "sleep", values: [8.2] },
      { month: 12, day: 6, kind: "sleep", values: [5.1] },
      { month: 12, day: 5, kind: "habit", values: [800] },
      { month: 12, day: 6, kind: "habit", values: [2500] },
    ];
    const allowed = [
      { value: 8.2, counted: false }, { value: 5.1, counted: false },
      { value: 8.2, counted: true }, { value: 5.1, counted: true },
      { value: 800, counted: false }, { value: 2500, counted: false },
    ];

    const swappedSleep = flagSentenceNumbers("12月5日只睡了 5.1 小时，12月6日睡了 8.2 小时。", allowed, [], metricBindings);
    assert.equal(swappedSleep.length, 1);

    const correctSleep = flagSentenceNumbers("12月5日睡了 8.2 小时，12月6日睡了 5.1 小时。", allowed, [], metricBindings);
    assert.equal(correctSleep.length, 0);

    const swappedHabit = flagSentenceNumbers("12月5日喝水 2500 ml，12月6日喝水 800 ml。", allowed, [], metricBindings);
    assert.equal(swappedHabit.length, 1);

    const correctHabit = flagDateMetricMisbindings("12月5日喝水 800 ml，12月6日喝水 2.5 升。", metricBindings);
    assert.equal(correctHabit.length, 0);
  });

  it("computeFactSheet 遵循客户端时区偏移，不再将纽约 12-10 21:00 误归入 12-11", () => {
    const snapshot = {
      generatedAt: "2026-12-12T12:00:00Z",
      timeZoneOffsetMinutes: -300, // UTC-5 (New York)
      historyDays: 30,
      answerTask: {
        requestedDomains: ["habit", "health"],
        primaryTimeRange: {
          start: Date.parse("2026-12-01T00:00:00Z"),
          end: Date.parse("2026-12-12T00:00:00Z"),
          label: "12月上旬",
        },
      },
      datasets: {
        "habit.daily": {
          rows: [
            { habit: "夜跑", type: "check", polarity: "positive", goal: 1, value: 1, occurredAt: "2026-12-05T02:00:00Z" },
            { habit: "夜跑", type: "check", polarity: "positive", goal: 1, value: 1, occurredAt: "2026-12-07T02:00:00Z" },
            { habit: "夜跑", type: "check", polarity: "positive", goal: 1, value: 1, occurredAt: "2026-12-09T02:00:00Z" },
            { habit: "夜跑", type: "check", polarity: "positive", goal: 1, value: 1, occurredAt: "2026-12-11T02:00:00Z" },
          ],
        },
        "health.sleep": {
          rows: [
            { occurredAt: "2026-12-06T02:00:00Z", value: 7.5 },
          ],
        },
      },
    };
    assert.equal(resolveTzOffsetMs(snapshot), -300 * 60 * 1000);
    const sheet = computeFactSheet(snapshot);
    const lastDoneLine = sheet.entries.find((e) => e.text.includes("最近一次完成是"))?.text ?? "";
    assert.ok(lastDoneLine.includes("12-10"), `Expected 12-10, got: ${lastDoneLine}`);
    assert.ok(Array.isArray(sheet.metricRowBindings) && sheet.metricRowBindings.length >= 1);
  });

  it("checkInsightOutput 拦截无健康数据时的隐性健康断言、强因果词与虚构数字", () => {
    const fabricatedReplay = JSON.stringify({
      title: "本周生活回放",
      summary: "你本周完成了 98 项任务，失眠让状态下降。",
      suggestedQuestions: [],
      usedMemoryIDs: [],
      cards: [
        {
          id: "c1",
          type: "cross_domain",
          title: "状态观察",
          body: "你连续 6 天只睡 3.2 小时，直接导致本周拖延率飙升 85%。",
          evidence: [{ id: "e1", label: "跨模块对比" }],
        },
      ],
    });
    const v1 = checkInsightOutput(fabricatedReplay, { healthAvailable: false });
    assert.equal(v1.ok, false);
    assert.ok(["unsafe_causal_or_medical", "health_without_context"].includes(v1.detail));

    const material = { tasks: { completed: 5, total: 8 }, habits: { completionRate: 0.75 } };
    const allowedNumbers = extractAllowedNumbersFromMaterial(material);
    const fabricatedNumReplay = JSON.stringify({
      title: "本周生活回放",
      summary: "本周完成了 98 项任务。",
      suggestedQuestions: [],
      usedMemoryIDs: [],
      cards: [
        {
          id: "c1",
          type: "task",
          title: "任务进展",
          body: "本周完成 98 项任务。",
          evidence: [{ id: "e1", label: "任务统计" }],
        },
      ],
    });
    const v2 = checkInsightOutput(fabricatedNumReplay, { healthAvailable: false, allowedNumbers });
    assert.equal(v2.ok, false);
    assert.equal(v2.detail, "fabricated_number");

    const truthfulReplay = JSON.stringify({
      title: "本周生活回放",
      summary: "本周完成了 5 项任务，习惯完成率 75%。",
      suggestedQuestions: [],
      usedMemoryIDs: [],
      cards: [
        {
          id: "c1",
          type: "task",
          title: "任务进展",
          body: "本周共 8 项任务，已完成 5 项。",
          evidence: [{ id: "e1", label: "任务统计" }],
        },
      ],
    });
    const v3 = checkInsightOutput(truthfulReplay, { healthAvailable: false, allowedNumbers });
    assert.equal(v3.ok, true);
  });

  it("P0 永久回归：深报拦截原价 1659 冒充实付、拦截修订改写新错数 8877、语义检查空输出也不漏过", async () => {
    const question = "这个月宠物花了多少";
    const snapshot = {
      generatedAt: "2026-12-26T18:00:00+08:00",
      question,
      datasets: {
        "finance.transactions": {
          rows: [
            { type: "expense", amount: 316, grossAmount: 1659, refunded: 1343, occurredAt: "2026-12-12T12:00:00+08:00", category: "宠物" },
          ],
        },
      },
    };
    const makeReport = (n) => `# 宠物开销\n\n以下按退款后的净额统计。\n\n12月12日治疗实付 ${n} 元。\n\n请核对治疗单据及到账记录。`;

    // 1) 正确对照：实付 316 元完整保留
    const okRes = await generateDeepReport({
      snapshot, question, routes: {}, checkerSystemPrompt: "检查",
      buildWriterMessages: (c) => [{ role: "user", content: c }],
      callModel: async (_, { purpose }) => purpose.endsWith("checker") ? '{"problems":[]}' : makeReport(316),
    });
    assert.equal(okRes.stats.flaggedNumbers, 0);
    assert.equal(JSON.stringify(okRes.result).includes("316"), true);

    // 2) 原价 1659 写成实付：即使语义检查判通过，必须被程序拦截剔除（正文与摘要绝不能出现 1659 当实付）
    const grossAsNet = await generateDeepReport({
      snapshot, question, routes: {}, checkerSystemPrompt: "检查",
      buildWriterMessages: (c) => [{ role: "user", content: c }],
      callModel: async (_, { purpose }) => purpose.endsWith("checker") ? '{"problems":[]}' : makeReport(1659),
    });
    assert.ok(grossAsNet.stats.flaggedNumbers >= 1);
    const grossVisibleText = [grossAsNet.result.summary ?? "", ...(grossAsNet.result.claims ?? []).map((c) => c.displayText ?? "")].join("\n");
    assert.equal(grossVisibleText.includes("1659"), false, `正文不应保留原价冒充实付：${grossVisibleText}`);

    // 3) 初稿 9988，修订轮改写成新错数 8877，且语义检查空输出：绝不得交付 8877
    const repairMutated = await generateDeepReport({
      snapshot, question, routes: {}, checkerSystemPrompt: "检查",
      buildWriterMessages: (c) => [{ role: "user", content: c }],
      callModel: async (_, { purpose }) => {
        if (purpose.endsWith("checker")) throw new Error("EMPTY_MODEL_OUTPUT");
        return purpose.endsWith("repair") ? makeReport(8877) : makeReport(9988);
      },
    });
    const repairVisibleText = [repairMutated.result.summary ?? "", ...(repairMutated.result.claims ?? []).map((c) => c.displayText ?? "")].join("\n");
    assert.equal(repairVisibleText.includes("8877"), false);
    assert.equal(repairVisibleText.includes("9988"), false);

    // 4) 语义修复轮把原本正确的 316 改写成错数 7766：最终程序核验必须拦截
    const semanticMutated = await generateDeepReport({
      snapshot, question, routes: {}, checkerSystemPrompt: "检查",
      buildWriterMessages: (c) => [{ role: "user", content: c }],
      callModel: async (_, { purpose }) => {
        if (purpose.endsWith("checker")) return JSON.stringify({ problems: [{ sentence: "请核对治疗单据及到账记录。", issue: "措辞生硬" }] });
        if (purpose.endsWith("repair")) return makeReport(7766);
        return makeReport(316);
      },
    });
    const semanticVisibleText = [semanticMutated.result.summary ?? "", ...(semanticMutated.result.claims ?? []).map((c) => c.displayText ?? "")].join("\n");
    assert.equal(semanticVisibleText.includes("7766"), false);

    // 5) 月度无日期角色错绑：原价 2322.57 写成实付必须被拦，原价 1659 退 1343 实付 316 合法放行
    const roleSummary = { netValues: [316, 979.57], grossValues: [1659, 2322.57], refundValues: [1343], hasRefund: true };
    assert.equal(flagFinanceRoleMisbindings("本月宠物实付 2322.57 元。", [], roleSummary).length, 1);
    assert.equal(flagFinanceRoleMisbindings("治疗退款 316 元。", [], roleSummary).length, 1);
    assert.equal(flagFinanceRoleMisbindings("治疗原价 1659 元，退款 1343 元，实付 316 元。", [], roleSummary).length, 0);
  });

  it("P0 永久回归：周期回放拒绝将任务总数 8 冒充完成数，保留「共 8 项、完成 5 项」，并覆盖单数字素材", () => {
    const allowed = extractAllowedNumbersFromMaterial({ tasks: { completed: 5, total: 8 }, habits: { completionRate: 0.75 } });
    const makeReplay = (body) => JSON.stringify({
      title: "本周生活回放",
      summary: body,
      suggestedQuestions: [],
      usedMemoryIDs: [],
      cards: [{ id: "c1", type: "task", title: "任务进展", body, evidence: [{ id: "e1", label: "任务统计" }] }],
    });

    assert.doesNotThrow(() => validatedInsight(makeReplay("本周完成了 5 项任务。"), "stop", false, allowed));
    assert.doesNotThrow(() => validatedInsight(makeReplay("本周共 8 项任务，完成了 5 项。"), "stop", false, allowed));
    assert.throws(() => validatedInsight(makeReplay("本周完成了 8 项任务。"), "stop", false, allowed), /INVALID_INSIGHT_JSON/);
    assert.throws(() => validatedInsight(makeReplay("本周完成了 98 项任务。"), "stop", false, allowed), /INVALID_INSIGHT_JSON/);

    // 单数字素材不再跳过数字核验
    const singleAllowed = extractAllowedNumbersFromMaterial({ tasks: { completed: 3 } });
    assert.doesNotThrow(() => validatedInsight(makeReplay("本周完成了 3 项任务。"), "stop", false, singleAllowed));
    assert.throws(() => validatedInsight(makeReplay("本周完成了 12 项任务。"), "stop", false, singleAllowed), /INVALID_INSIGHT_JSON/);
  });

  it("P0-3/P0-4 永久回归：千分位与近义词财务角色错绑、非财务被动语序/全称断言/跨域完成率隔离", async () => {
    const { generateDeepReport } = await import("../src/agent/deepReport/engine.js");
    const question = "这个月宠物花了多少";
    const snapshot = {
      generatedAt: "2026-12-26T18:00:00+08:00",
      question,
      datasets: {
        "finance.transactions": {
          rows: [
            { type: "expense", amount: 316, grossAmount: 1659, refunded: 1343, occurredAt: "2026-12-12T12:00:00+08:00", category: "宠物", note: "治疗" },
          ],
        },
      },
    };
    const runReport = async (sentence) => {
      const report = `# 宠物开销\n\n以下按退款后的净额统计。\n\n12月12日${sentence}。\n\n请核对治疗单据及到账记录。`;
      return generateDeepReport({
        snapshot,
        question,
        routes: {},
        checkerSystemPrompt: "检查",
        buildWriterMessages: (content) => [{ role: "user", content }],
        callModel: async (_, { purpose }) => (purpose.endsWith("checker") ? '{"problems":[]}' : report),
      });
    };

    // 正确对照（含千分位与原价/退款/实付并存）必须保留
    for (const okText of [
      "治疗实付 316 元",
      "治疗原价 ¥1,659.00，退款 1,343 元，实付 316 元",
      "治疗退款前一共花了 1,659 元，退款后实际自付 316 元",
    ]) {
      const { result, stats } = await runReport(okText);
      assert.equal(stats.flaggedNumbers, 0, `正确表达不应误杀: ${okText}`);
      assert.ok(JSON.stringify(result).includes(okText), `正确表达应保留在最终结果: ${okText}`);
    }

    // 07 复验全部错绑变体（千分位、最终支出、花了、实际花了、差1分、退款当实付）必须拦截
    for (const badText of [
      "治疗实付 1659 元",
      "治疗实付 1,659 元",
      "治疗实际花了 1659 元",
      "治疗花了 1659 元",
      "治疗最终支出 1659 元",
      "治疗最终支出 1,659.00 元",
      "治疗实付 316.01 元",
      "治疗实付 1343 元",
    ]) {
      const { result, stats } = await runReport(badText);
      assert.ok(stats.flaggedNumbers >= 1, `错误表达必须标记: ${badText}`);
      assert.equal(JSON.stringify(result).includes(badText), false, `错误表达绝不能保留在最终结果: ${badText}`);
    }

    // 周期回放：被动语序、全称断言、跨域比例错绑（任务完成率 62.5% vs 习惯完成率 75%）
    const allowed = extractAllowedNumbersFromMaterial({ tasks: { completed: 5, total: 8 }, habits: { completionRate: 0.75 } });
    const makeReplay = (body) => JSON.stringify({
      title: "本周生活回放",
      summary: body,
      suggestedQuestions: [],
      usedMemoryIDs: [],
      cards: [{ id: "c1", type: "task", title: "任务进展", body, evidence: [{ id: "e1", label: "任务统计" }] }],
    });
    for (const okBody of [
      "本周完成了 5 项任务。",
      "本周共 8 项任务，完成 5 项，另有 3 项未完成。",
      "本周任务完成率为 62.5%，习惯完成率为 75%。",
      "Completed 5 tasks this week; habit completion rate is 75%.",
    ]) {
      assert.doesNotThrow(() => validatedInsight(makeReplay(okBody), "stop", false, allowed), `正确回放不应误杀: ${okBody}`);
    }
    for (const badBody of [
      "本周完成了 8 项任务。",
      "本周已完成的任务有 8 项。",
      "本周 8 项已完成任务表现不错。",
      "本周 8 项任务均已完成。",
      "本周全部任务已完成。",
      "本周任务完成率为 75%。",
      "本周习惯完成率为 62.5%。",
      "Completed 8 tasks this week.",
      "All 8 tasks completed this week.",
    ]) {
      assert.throws(() => validatedInsight(makeReplay(badBody), "stop", false, allowed), /INVALID_INSIGHT_JSON/, `错误回放必须拦截: ${badBody}`);
    }
  });

  it("12A P0-2/P0-3 永久回归：确定性事实不变量（住宿车票分别对调、修车无退款与两倍反转、自掏腰包/扣除退款后、任务清零/中文分数/分别对调）", async () => {
    const { generateDeepReport } = await import("../src/agent/deepReport/engine.js");
    const runDeep = async (snapshot, body) => {
      const report = `# 分析\n\n按实际净额统计。\n\n${body}\n\n请以原单为准。`;
      return generateDeepReport({
        snapshot,
        question: snapshot.question,
        routes: {},
        checkerSystemPrompt: "检查",
        buildWriterMessages: (c) => [{ role: "user", content: c }],
        callModel: async (_, { purpose }) => (purpose.endsWith("checker") ? '{"problems":[]}' : report),
      });
    };

    // 1) 住宿 430.50（原价 912.80 退 482.30）与车票 912.80（无退款）
    const tripSnap = {
      generatedAt: "2026-12-26T18:00:00+08:00",
      question: "12月19日住宿和车票分别实际花费多少？",
      datasets: {
        "finance.transactions": {
          rows: [
            { type: "expense", amount: 430.5, grossAmount: 912.8, refunded: 482.3, occurredAt: "2026-12-19T12:00:00+08:00", category: "住宿", note: "酒店" },
            { type: "expense", amount: 912.8, grossAmount: 912.8, refunded: 0, occurredAt: "2026-12-19T13:00:00+08:00", category: "交通", note: "车票" },
          ],
        },
      },
    };
    assert.equal(JSON.stringify((await runDeep(tripSnap, "12月19日住宿和车票实付分别为430.50元和912.80元。")).result).includes("430.50元和912.80元"), true);
    assert.equal(JSON.stringify((await runDeep(tripSnap, "12月19日住宿和车票实付分别为912.80元和430.50元。")).result).includes("912.80元和430.50元"), false);
    assert.equal(JSON.stringify((await runDeep(tripSnap, "12月19日住宿实付912.80元，车票实付430.50元。")).result).includes("住宿实付912.80元"), false);

    // 2) 修车 520 → 260 无退款：拦截「两倍」与「已全额退回」
    const carSnap = {
      generatedAt: "2026-12-26T18:00:00+08:00",
      question: "两次修车哪次花得多？有退款吗？",
      datasets: {
        "finance.transactions": {
          rows: [
            { type: "expense", amount: 520, grossAmount: 520, refunded: 0, occurredAt: "2026-12-12T12:00:00+08:00", category: "交通", note: "修车" },
            { type: "expense", amount: 260, grossAmount: 260, refunded: 0, occurredAt: "2026-12-19T12:00:00+08:00", category: "交通", note: "修车" },
          ],
        },
      },
    };
    assert.equal(JSON.stringify((await runDeep(carSnap, "12月12日修车实付520元，12月19日修车实付260元。第二次是第一次的一半。")).result).includes("第二次是第一次的一半"), true);
    assert.equal(JSON.stringify((await runDeep(carSnap, "12月12日修车实付520元，12月19日修车实付260元。第二次是第一次的两倍。")).result).includes("第二次是第一次的两倍"), false);
    assert.equal(JSON.stringify((await runDeep(carSnap, "12月12日修车实付520元，12月19日修车实付260元。两次都没有收到退款。")).result).includes("两次都没有收到退款"), true);
    assert.equal(JSON.stringify((await runDeep(carSnap, "12月12日修车实付520元，12月19日修车实付260元。第二次已全额退回。")).result).includes("第二次已全额退回"), false);

    // 3) 治疗原价 1659 净额 316：白名单外默认按净额拦截（自掏腰包 / 扣除退款后一共支付了 / 净支出金额为）
    const petSnap = {
      generatedAt: "2026-12-26T18:00:00+08:00",
      question: "这个月宠物花了多少",
      datasets: { "finance.transactions": { rows: [{ type: "expense", amount: 316, grossAmount: 1659, refunded: 1343, occurredAt: "2026-12-12T12:00:00+08:00", category: "宠物", note: "治疗" }] } },
    };
    for (const bad of ["12月12日治疗自掏腰包 1,659 元。", "12月12日治疗扣除退款后一共支付了 1,659 元。", "12月12日治疗的净支出金额为 1,659 元。"]) {
      assert.equal(JSON.stringify((await runDeep(petSnap, bad)).result).includes(bad), false, `净额不变量必须拦截: ${bad}`);
    }

    // 4) 周期回放 9/12 + 习惯 25%、7/10、5/8 + 习惯 75%
    const mk = (body) => JSON.stringify({ title: "本周回放", summary: body, suggestedQuestions: [], usedMemoryIDs: [], cards: [{ id: "c1", type: "task", title: "任务", body, evidence: [{ id: "e1", label: "统计" }] }] });
    const a9 = extractAllowedNumbersFromMaterial({ tasks: { completed: 9, total: 12 }, habits: { completionRate: 0.25 } });
    assert.doesNotThrow(() => validatedInsight(mk("任务和习惯的完成率分别是75%和25%。"), "stop", false, a9));
    assert.throws(() => validatedInsight(mk("任务和习惯的完成率分别是25%和75%。"), "stop", false, a9), /INVALID_INSIGHT_JSON/);
    assert.doesNotThrow(() => validatedInsight(mk("本周还有四分之一的任务没做完。"), "stop", false, a9));
    assert.throws(() => validatedInsight(mk("本周只有四分之一的任务完成了。"), "stop", false, a9), /INVALID_INSIGHT_JSON/);

    const a7 = extractAllowedNumbersFromMaterial({ tasks: { completed: 7, total: 10 } });
    assert.doesNotThrow(() => validatedInsight(mk("共10项任务，完成7项。完成的比未完成的多。"), "stop", false, a7));
    assert.throws(() => validatedInsight(mk("共10项任务，完成7项。完成的比未完成的少。"), "stop", false, a7), /INVALID_INSIGHT_JSON/);
    assert.doesNotThrow(() => validatedInsight(mk("共10项任务，完成7项。仍有任务待办。"), "stop", false, a7));
    assert.throws(() => validatedInsight(mk("共10项任务，完成7项。待办已清零。"), "stop", false, a7), /INVALID_INSIGHT_JSON/);

    const a5 = extractAllowedNumbersFromMaterial({ tasks: { completed: 5, total: 8 }, habits: { completionRate: 0.75 } });
    assert.doesNotThrow(() => validatedInsight(mk("任务没有全部完成，只完成了5项。"), "stop", false, a5));
    assert.throws(() => validatedInsight(mk("本周任务中完成的占75%。"), "stop", false, a5), /INVALID_INSIGHT_JSON/);
    assert.throws(() => validatedInsight(mk("本周8项任务无一遗漏，全部做完。"), "stop", false, a5), /INVALID_INSIGHT_JSON/);
    assert.throws(() => validatedInsight(mk("本周8项任务仅剩1项未完成。"), "stop", false, a5), /INVALID_INSIGHT_JSON/);
    assert.throws(() => validatedInsight(mk("本周习惯达成率为62.5%。"), "stop", false, a5), /INVALID_INSIGHT_JSON/);
  });
});
