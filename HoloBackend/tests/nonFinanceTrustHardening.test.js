import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { flagSentenceNumbers, flagDateMetricMisbindings } from "../src/agent/deepReport/numberCheck.js";
import { computeFactSheet, resolveTzOffsetMs } from "../src/agent/deepReport/factComputator.js";
import { checkInsightOutput, extractAllowedNumbersFromMaterial } from "../src/agent/insightOutputValidator.js";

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
});
