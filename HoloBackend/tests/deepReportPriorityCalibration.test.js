import { test } from "node:test";
import assert from "node:assert/strict";
import { computeFactSheet } from "../src/agent/deepReport/factComputator.js";
import { layoutBlock } from "../src/agent/deepReport/engine.js";

function baseSnapshot(priorityCalibrationSummary, scenarioID = "priorityDrift") {
  return {
    generatedAt: "2026-11-29T12:00:00+08:00",
    historyDays: 180,
    answerTask: {
      scenarioID,
      userQuestion: "测试重心校准",
      questionKind: "diagnosis",
      primaryTimeRange: {
        label: "最近90天",
        start: Math.floor(Date.parse("2026-08-31T00:00:00+08:00") / 1000),
        end: Math.floor(Date.parse("2026-11-29T12:00:00+08:00") / 1000),
      },
      answerChecklist: [],
    },
    datasets: {
      "finance.transactions": {
        rows: [
          { occurredAt: "2026-11-10T12:00:00+08:00", amount: 6420, type: "expense", category: "摄影器材", text: "胶片相机", account: "现金" },
        ],
      },
    },
    priorityCalibrationSummary,
  };
}

test("言行偏差校准（饱满态 >=14 天）：输出目标停滞与支出/想法事实进白名单，不报无目标记录", () => {
  const snapshot = baseSnapshot({
    windowDays: 90,
    activeRecordDays: 86,
    activeGoals: [
      {
        title: "拿下 CFA 二级证书",
        domain: "学习",
        createdDaysAgo: 321,
        stagnantDays: 42,
        progressPercent: 25,
        linkedTasksDoneInWindow: 0,
        linkedHabitsDaysInWindow: 0,
      },
    ],
    topExpenseCategories: [
      { name: "摄影器材", amount: 6420, count: 19, sharePercent: 62 },
    ],
    topExpenseProjects: [
      { name: "街头暗房项目", amount: 2100, count: 6 },
    ],
    topCompletedTaskContexts: ["独立产品（18 项）", "摄影外拍（9 项）"],
    thoughtCountInWindow: 47,
  });

  const sheet = computeFactSheet(snapshot);
  assert.match(sheet.text, /【重心与言行偏差校准（主观目标 vs 客观投入）】/);
  assert.match(sheet.text, /有效记录覆盖：近 90 天共有 86 天留下记录/);
  assert.match(sheet.text, /进行中目标「拿下 CFA 二级证书」（学习）：已创建 321 天，距最近推进已停滞 42 天，当前进度 25%/);
  assert.match(sheet.text, /摄影器材 6420\.00 元（19 笔，占 62%）/);
  assert.match(sheet.text, /近 90 天共写下 47 条想法/);
  assert.equal(sheet.text.includes("目标进度：快照里没有目标进度记录，不能判断"), false);

  const near = (v) => sheet.whitelist.some((x) => Math.abs(x.value - v) <= Math.max(0.05, Math.abs(v) * 0.02));
  assert.equal(near(42), true);
  assert.equal(near(86), true);
  assert.equal(near(47), true);

  const layout = layoutBlock(sheet);
  assert.match(layout, /【重心校准】/);
  assert.match(layout, /## 嘴上立的目标 vs 实际投入/);
});

test("言行偏差校准（稀疏态 <14 天）：触发诚实降级护栏，不推导权重排序", () => {
  const snapshot = baseSnapshot({
    windowDays: 90,
    activeRecordDays: 2,
    activeGoals: [
      {
        title: "每周读完一本书",
        domain: "学习",
        createdDaysAgo: 1,
        stagnantDays: 1,
        progressPercent: null,
        linkedTasksDoneInWindow: 0,
        linkedHabitsDaysInWindow: 0,
      },
    ],
    topExpenseCategories: [
      { name: "餐饮", amount: 146, count: 5, sharePercent: 100 },
    ],
    topExpenseProjects: [],
    topCompletedTaskContexts: [],
    thoughtCountInWindow: 1,
  });

  const sheet = computeFactSheet(snapshot);
  assert.match(sheet.text, /样本覆盖不足：近 90 天仅 2 天有记录（不足 14 天门槛）/);
  assert.equal(sheet.priorityCalibration.sparse, true);

  const layout = layoutBlock(sheet);
  assert.match(layout, /【重心校准 · 样本不足护栏】/);
  assert.match(layout, /刚记下 2 天日常，还不足以判断长期重心偏移/);
});
